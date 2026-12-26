// llm_engine.sv - the stories260K language model as pure logic.
//
// No processor and no instructions. A fixed state machine walks the model
// (embedding, 5 transformer layers, classifier) and drives one shared datapath:
//   - 64 multiply lanes feeding an adder tree with taps at 8 (one attention
//     head) and 64 (one matrix row), plus 64 per-lane accumulators
//   - an output stage that applies each row's scale and rounds
//   - small units for RoPE, SwiGLU, softmax normalization and argmax
// Every result matches model/fxmodel.c bit for bit.
`default_nettype none

module llm_engine #(
    parameter MEM = "mem/"
) (
    input  wire         clk,
    input  wire         rst,
    input  wire         start,          // pulse: write a story
    input  wire  [8:0]  prompt_sel,     // which of the 512 prompts in prompts.mem ...
    input  wire         prompt_typed,   // ... or 1: the typed prompt, from the tokenizer
    output logic [5:0]  tp_addr,        // typed prompt: which token
    input  wire  [8:0]  tp_tok,         // typed prompt: that token, two clocks later (0 past the end)
    input  wire  [8:0]  steps,          // positions to run, <= MAXPOS (256 like llama2.c)
    output logic        busy,
    output logic        tok_valid,      // one pulse per printed token
    output logic [8:0]  tok_id,
    output logic        tok_after_bos,  // previous token was BOS: drop a leading space
    output logic        tok_prompt,     // this token is part of the prompt, not written by the model
    output logic        done,           // pulse when the story ends
    output logic [8:0]  ntok,           // tokens timed (pos - 1, as llama2.c counts)
    output logic [31:0] ncycles         // clocks from the first token to the end
);
`include "params.vh"

    localparam int FX = 16, FH = 16, FE = 10, RSF = 9, SIGF = 7;
    localparam int WORDS_L = 728, ROWS_L = 600;
    localparam int W_WO = 128, W_W13 = 192, W_W2 = 536;
    localparam int W_CLS = 5 * WORDS_L, S_CLS = 5 * ROWS_L;
    localparam int NWORDS = W_CLS + 512, NROWS = S_CLS + 512;
    localparam int NS = 18;  // tag pipeline length

    localparam logic [1:0] K_MM = 2'd0, K_SS = 2'd1, K_SC = 2'd2, K_AV = 2'd3;
    localparam logic [1:0] D_QKV = 2'd0, D_RES = 2'd1, D_ACT = 2'd2, D_ARG = 2'd3;

    typedef struct packed {
        logic [1:0]  kind;
        logic [1:0]  dest;
        logic [8:0]  row;
        logic [1:0]  chunk;
        logic        first;
        logic        last;
        logic [12:0] w_addr;
        logic [11:0] s_addr;
        logic [10:0] kv_addr;
        logic [7:0]  t;
        logic [15:0] sm;
        logic [5:0]  se;
    } tag_t;

    typedef enum logic [4:0] {
        P_IDLE, P_START, P_EMB, P_NOR, P_NSH, P_NSS, P_QKV, P_KVW, P_ATT1, P_ATT2,
        P_ATTN, P_WO, P_W13, P_HB, P_W2, P_CLS, P_NEXT, P_DONE
    } phase_t;

    // ------------------------------------------------------------ helpers
    function automatic logic signed [15:0] sat16(input logic signed [63:0] v);
        if (v > 64'sd32767) return 16'sh7fff;
        if (v < -64'sd32768) return 16'sh8000;
        return v[15:0];
    endfunction
    function automatic logic signed [23:0] sat24(input logic signed [63:0] v);
        if (v > 64'sd8388607) return 24'sh7fffff;
        if (v < -64'sd8388608) return 24'sh800000;
        return v[23:0];
    endfunction
    function automatic logic signed [31:0] sat32(input logic signed [63:0] v);
        if (v > 64'sd2147483647) return 32'sh7fffffff;
        if (v < -64'sd2147483648) return 32'sh80000000;
        return v[31:0];
    endfunction
    function automatic logic [5:0] nbits(input logic [39:0] v);  // bits needed for v
        nbits = 0;
        for (int i = 0; i < 40; i++) if (v[i]) nbits = 6'(i + 1);
    endfunction
    function automatic logic [4:0] bfp_shift(input logic [31:0] orv);  // shift so values fit int16
        logic [5:0] n;
        n = nbits({8'd0, orv});
        return n > 15 ? 5'(n - 15) : 5'd0;
    endfunction
    function automatic logic [31:0] abs32(input logic signed [31:0] v);
        return v[31] ? 32'(-v) : 32'(v);
    endfunction

    // ------------------------------------------------------------ state
    phase_t      phase;
    logic [8:0]  token, pos, pnext, bidx;
    logic [2:0]  layer;
    logic [1:0]  nsel;      // which norm: 0 attention, 1 ffn, 2 final
    logic [8:0]  psel;
    logic        typed;
    logic [8:0]  steps_r;
    logic [2:0]  sub;
    logic [9:0]  cnt, cnt_max;
    logic [7:0]  w2row;
    logic [1:0]  w2ch;
    logic        issuing;
    logic [9:0]  inflight;
    logic        cyc_en;

    // phase constants for the shared datapath
    logic [4:0]        sh_cur;    // block-floating-point shift of the matmul input
    logic              qsrc;      // matmul input: 0 = vin, 1 = hbuf
    logic [23:0]       eps_cur;
    logic [16:0]       o_rm, n_rm;
    logic signed [7:0] o_re, o_fxin, o_fout, n_re;
    logic [4:0]        ssh;
    logic [31:0]       orv, orh;
    logic [31:0]       cs[4];     // RoPE {sin, cos} for this position

    // vectors
    logic signed [31:0] x[64];     // residual stream, 16 fractional bits
    logic signed [31:0] vin[64];   // matmul input (x copy, or attention output)
    logic signed [31:0] hbuf[192]; // FFN hidden vector, zero padded to 192
    logic signed [15:0] qv[64], kv[32], vv[32];
    logic signed [41:0] acc[64];
    logic [23:0]        ssum[8];
    logic signed [23:0] smax[8];
    logic signed [58:0] best;

    wire [4:0] fq = F_Q[layer*5+:5], fk = F_K[layer*5+:5], fv = F_V[layer*5+:5];
    wire [12:0] wbase = 13'(layer * WORDS_L);
    wire [11:0] sbase = 12'(layer * ROWS_L);
    wire [10:0] kvbase = {layer, 8'd0};

    // ------------------------------------------------------------ memories
    tag_t tg[1:NS];
    logic vld[1:NS];

    logic [767:0]  wdata;
    logic [23:0]   sdata;   // {2'b0, se[5:0], sm[15:0]}: whole hex digits in scales.hex
    logic [511:0]  kdata, vdata, kpack, vpack;
    logic [191:0]  scdata, sc_wdata;
    logic [1023:0] edata;
    logic [31:0]   rdata;
    logic [8:0]    pdata;
    logic [15:0]   rsq_q, rcp_q, sig_q;
    logic [15:0]   ex_q[8];
    logic [8:0]    emb_addr;
    logic [9:0]    rope_addr;
    logic [13:0]   pr_addr;
    logic [10:0]   rs_idx;
    logic [9:0]    na_idx;
    logic [11:0]   sg_idx;
    logic [9:0]    ex_f[8];
    logic [23:0]   eps_tab[32];
    initial $readmemh({MEM, "eps.hex"}, eps_tab);

    always_comb
        for (int j = 0; j < 32; j++) begin
            kpack[j*16+:16] = kv[j];
            vpack[j*16+:16] = vv[j];
        end

    wire kv_we = (phase == P_KVW);
    wire [10:0] kv_waddr = kvbase + 11'(pos);
    wire sc_we = vld[13] && tg[13].kind == K_SC;

    rom2 #(.W(768), .D(NWORDS), .FILE({MEM, "weights.hex"})) u_w (.clk(clk), .addr(tg[5].w_addr), .q(wdata));
    rom2 #(.W(24), .D(NROWS), .FILE({MEM, "scales.hex"})) u_s (.clk(clk), .addr(tg[5].s_addr), .q(sdata));
    rom2 #(.W(1024), .D(512), .FILE({MEM, "emb.hex"})) u_e (.clk(clk), .addr(emb_addr), .q(edata));
    rom2 #(.W(32), .D(1024), .FILE({MEM, "rope.hex"})) u_r (.clk(clk), .addr(rope_addr), .q(rdata));
    rom2 #(.W(9), .D(16384), .FILE({MEM, "prompts.mem"}), .BIN(1'b1)) u_p (.clk(clk), .addr(pr_addr), .q(pdata));  // 512 x 32 tokens
    rom2 #(.W(16), .D(1536), .FILE({MEM, "rsqrt.hex"})) u_rs (.clk(clk), .addr(rs_idx), .q(rsq_q));
    rom2 #(.W(16), .D(1024), .FILE({MEM, "recip.hex"})) u_rc (.clk(clk), .addr(na_idx), .q(rcp_q));
    rom2 #(.W(16), .D(4096), .FILE({MEM, "sigmoid.hex"})) u_sg (.clk(clk), .addr(sg_idx), .q(sig_q));
    for (genvar g = 0; g < 4; g++) begin : g_exp
        rom2_dp #(.W(16), .D(1024), .FILE({MEM, "exp2.hex"})) u_x (
            .clk(clk), .addr_a(ex_f[2*g]), .addr_b(ex_f[2*g+1]), .q_a(ex_q[2*g]), .q_b(ex_q[2*g+1]));
    end
    ram2 #(.W(512), .D(1280)) u_k (.clk(clk), .we(kv_we), .waddr(kv_waddr), .wdata(kpack), .raddr(tg[5].kv_addr), .q(kdata));
    ram2 #(.W(512), .D(1280)) u_v (.clk(clk), .we(kv_we), .waddr(kv_waddr), .wdata(vpack), .raddr(tg[5].kv_addr), .q(vdata));
    ram2 #(.W(192), .D(256)) u_sc (.clk(clk), .we(sc_we), .waddr(tg[13].t), .wdata(sc_wdata), .raddr(tg[1].t), .q(scdata));

    // ------------------------------------------------------------ issue
    tag_t iss;
    logic iss_v, na_iss;
    always_comb begin
        iss = '0;
        iss.first = 1'b1;
        iss.last = 1'b1;
        iss_v = issuing && phase inside {P_NSS, P_QKV, P_ATT1, P_ATT2, P_WO, P_W13, P_W2, P_CLS};
        case (phase)
            P_NSS: iss.kind = K_SS;
            P_QKV: begin
                iss.kind = K_MM; iss.dest = D_QKV; iss.row = 9'(cnt);
                iss.w_addr = wbase + 13'(cnt); iss.s_addr = sbase + 12'(cnt);
            end
            P_ATT1: begin
                iss.kind = K_SC; iss.t = 8'(cnt); iss.kv_addr = kvbase + 11'(cnt); iss.first = (cnt == 0);
            end
            P_ATT2: begin
                iss.kind = K_AV; iss.t = 8'(cnt); iss.kv_addr = kvbase + 11'(cnt); iss.first = (cnt == 0);
            end
            P_WO: begin
                iss.kind = K_MM; iss.dest = D_RES; iss.row = 9'(cnt);
                iss.w_addr = wbase + 13'(W_WO) + 13'(cnt); iss.s_addr = sbase + 12'(W_WO) + 12'(cnt);
            end
            P_W13: begin
                iss.kind = K_MM; iss.dest = D_ACT; iss.row = 9'(cnt);
                iss.w_addr = wbase + 13'(W_W13) + 13'(cnt); iss.s_addr = sbase + 12'(W_W13) + 12'(cnt);
            end
            P_W2: begin
                iss.kind = K_MM; iss.dest = D_RES; iss.row = 9'(w2row); iss.chunk = w2ch;
                iss.first = (w2ch == 0); iss.last = (w2ch == 2);
                iss.w_addr = wbase + 13'(W_W2) + 13'(cnt); iss.s_addr = sbase + 12'(W_W2) + 12'(w2row);
            end
            P_CLS: begin
                iss.kind = K_MM; iss.dest = D_ARG; iss.row = 9'(cnt);
                iss.w_addr = 13'(W_CLS) + 13'(cnt); iss.s_addr = 12'(S_CLS) + 12'(cnt);
            end
            default: ;
        endcase
        na_iss = issuing && phase == P_ATTN;
    end

    always_ff @(posedge clk) begin
        vld[1] <= iss_v;
        tg[1] <= iss;
        for (int i = 2; i <= NS; i++) begin
            vld[i] <= vld[i-1];
            tg[i] <= tg[i-1];
        end
        tg[8].sm <= sdata[15:0];  // the row scale joins the tag once it is read
        tg[8].se <= sdata[21:16];
        if (rst) for (int i = 1; i <= NS; i++) vld[i] <= 1'b0;
    end

    // ------------------------------------------------------------ front end
    // stage 7: quantize the matmul input to int16 (block floating point)
    logic signed [15:0] qz[64];
    always_ff @(posedge clk)
        for (int i = 0; i < 64; i++) begin
            logic signed [32:0] v, r;
            v = qsrc ? 33'(hbuf[{tg[6].chunk, 6'(i)}]) : 33'(vin[i]);
            r = (v + (sh_cur == 0 ? 33'sd0 : (33'sd1 <<< (sh_cur - 1)))) >>> sh_cur;
            qz[i] <= sat16(64'(r));
        end

    // stages 4-7: softmax numerators p = 2^(score - max) for the value pass
    logic [13:0] n4[8], n5[8], n6[8];
    logic [15:0] p7[8];
    always_ff @(posedge clk)
        for (int h = 0; h < 8; h++) begin
            logic signed [24:0] d;
            d = 25'(smax[h]) - 25'($signed(scdata[h*24+:24]));
            n4[h] <= d[23:10];
            ex_f[h] <= d[9:0];
            n5[h] <= n4[h];
            n6[h] <= n5[h];
            p7[h] <= n6[h] >= 14'd16 ? 16'd0 : ex_q[h] >> n6[h][3:0];
        end

    // ------------------------------------------------------------ lanes + tree
    logic signed [17:0] la[64];
    logic signed [15:0] lb[64];
    logic signed [33:0] pr9[64], pr10[64];
    logic signed [35:0] s11[16];
    logic signed [36:0] s12[8];
    logic signed [39:0] s13;
    always_ff @(posedge clk) begin
        for (int i = 0; i < 64; i++) begin
            int ks;
            ks = ((i >> 4) << 3) | (i & 7);  // lane (head h, dim d) reads kv head h/2
            case (tg[7].kind)
                K_MM: begin la[i] <= 18'(qz[i]); lb[i] <= 16'($signed(wdata[i*12+:12])); end
                K_SS: begin la[i] <= 18'(qz[i]); lb[i] <= qz[i]; end
                K_SC: begin la[i] <= 18'(qv[i]); lb[i] <= $signed(kdata[ks*16+:16]); end
                default: begin la[i] <= $signed({2'b00, p7[i>>3]}); lb[i] <= $signed(vdata[ks*16+:16]); end
            endcase
            pr9[i] <= la[i] * lb[i];
            pr10[i] <= pr9[i];
        end
        for (int i = 0; i < 16; i++)
            s11[i] <= 36'(pr10[4*i]) + 36'(pr10[4*i+1]) + 36'(pr10[4*i+2]) + 36'(pr10[4*i+3]);
        for (int h = 0; h < 8; h++) s12[h] <= 37'(s11[2*h]) + 37'(s11[2*h+1]);
        s13 <= 40'(s12[0]) + 40'(s12[1]) + 40'(s12[2]) + 40'(s12[3]) +
               40'(s12[4]) + 40'(s12[5]) + 40'(s12[6]) + 40'(s12[7]);
    end

    // value pass: per-lane accumulators and per-head sums
    always_ff @(posedge clk) begin
        if (vld[10] && tg[10].kind == K_AV)
            for (int i = 0; i < 64; i++) acc[i] <= tg[10].first ? 42'(pr10[i]) : acc[i] + 42'(pr10[i]);
        if (vld[7] && tg[7].kind == K_AV)
            for (int h = 0; h < 8; h++) ssum[h] <= tg[7].first ? 24'(p7[h]) : ssum[h] + 24'(p7[h]);
    end

    // ------------------------------------------------------------ back ends
    // attention scores (stages 13-14)
    logic signed [23:0] scs13[8];
    always_ff @(posedge clk) begin
        for (int h = 0; h < 8; h++) scs13[h] <= sat24(64'(s12[h] >>> ssh));
        if (sc_we)
            for (int h = 0; h < 8; h++)
                if (tg[13].first || scs13[h] > smax[h]) smax[h] <= scs13[h];
    end
    always_comb for (int h = 0; h < 8; h++) sc_wdata[h*24+:24] = scs13[h];

    // RMSNorm scale (stages 14-18): 1/rms = rm * 2^-re
    logic [37:0] ssv14;
    logic [4:0]  rk15, rk16, rk17;
    always_ff @(posedge clk) begin
        logic [5:0] p, k;
        logic signed [7:0] sft;
        logic [37:0] mant;
        ssv14 <= 38'(s13) + 38'(eps_cur);
        p = nbits({2'b0, ssv14}) - 6'd1;
        k = p >> 1;
        sft = 8'(2 * k) - 8'(RSF);
        mant = sft >= 0 ? ssv14 >> sft : ssv14 << (-sft);
        rs_idx <= 11'(mant - 38'(1 << RSF));
        rk15 <= 5'(k);
        rk16 <= rk15;
        rk17 <= rk16;
        if (vld[17] && tg[17].kind == K_SS) begin
            n_rm <= {1'b0, rsq_q};
            n_re <= 8'(rk17) + 8'(sh_cur) - 8'sd3;
        end
    end

    // matmul rows: chunk sum (14), scale (15-17)
    logic signed [39:0] macc14, a15;
    logic [16:0]        m15;
    logic signed [7:0]  t15, t16;
    logic signed [57:0] p16;
    logic signed [58:0] y17;
    wire mm14 = vld[14] && tg[14].kind == K_MM && tg[14].last;
    always_ff @(posedge clk) begin
        logic signed [7:0] fo;
        logic [32:0] mm;
        if (vld[13] && tg[13].kind == K_MM) macc14 <= tg[13].first ? s13 : macc14 + s13;
        fo = tg[14].dest != D_QKV ? o_fout :
             tg[14].row < 64 ? 8'(fq) : tg[14].row < 96 ? 8'(fk) : 8'(fv);
        mm = 33'(tg[14].sm) * 33'(o_rm) + 33'd32768;
        m15 <= mm[32:16];
        t15 <= 8'(tg[14].se) + o_re + o_fxin - fo - 8'sd16;
        a15 <= macc14;
        p16 <= 58'(a15) * $signed({1'b0, m15});
        t16 <= t15;
        y17 <= t16 == 0 ? 59'(p16) : (59'(p16) + (59'sd1 <<< (t16 - 1))) >>> t16;
    end

    // post-processing (stage 18+)
    wire        mm17 = vld[17] && tg[17].kind == K_MM && tg[17].last;
    wire [8:0]  row17 = tg[17].row;
    wire [1:0]  dst17 = tg[17].dest;
    wire signed [15:0] y16s = sat16(64'(y17));
    wire signed [31:0] y32s = sat32(64'(y17));
    logic signed [15:0] hold_e;
    logic signed [31:0] rpa, rpb, rpc, rpd;
    logic [6:0]  rrow;
    logic        rv18;
    logic signed [31:0] h1h, a_h1[18:20], a_h3[18:21];
    logic [7:0]  a_row[18:22];
    logic        av[18:22];
    logic signed [33:0] s21;
    logic signed [65:0] p22;
    wire signed [65:0] r22 = (p22 + 66'sd32768) >>> 16;
    wire signed [31:0] hb22 = sat32(64'(r22));
    always_ff @(posedge clk) begin
        rv18 <= 1'b0;
        av[18] <= 1'b0;
        if (mm17 && dst17 == D_QKV) begin
            if (row17 >= 96) vv[row17-96] <= y16s;
            else if (!row17[0]) hold_e <= y16s;
            else begin
                logic signed [15:0] c, s;
                c = cs[row17[2:1]][15:0];
                s = cs[row17[2:1]][31:16];
                rpa <= hold_e * c;
                rpb <= y16s * s;
                rpc <= hold_e * s;
                rpd <= y16s * c;
                rrow <= row17[6:0];
                rv18 <= 1'b1;
            end
        end
        if (rv18) begin
            logic signed [32:0] a, b;
            logic signed [15:0] o0, o1;
            a = 33'(rpa) - 33'(rpb);
            b = 33'(rpc) + 33'(rpd);
            o0 = sat16((64'(a) + 64'sd8192) >>> 14);
            o1 = sat16((64'(b) + 64'sd8192) >>> 14);
            if (!rrow[6]) begin qv[6'(rrow - 7'd1)] <= o0; qv[rrow[5:0]] <= o1; end
            else begin kv[5'(rrow - 7'd65)] <= o0; kv[5'(rrow - 7'd64)] <= o1; end
        end
        if (mm17 && dst17 == D_ARG && (row17 == 0 || y17 > best)) begin
            best <= y17;
            bidx <= row17;
        end
        // SwiGLU: hb = silu(h1) * h3
        if (mm17 && dst17 == D_ACT) begin
            if (!row17[0]) h1h <= y32s;
            else begin
                logic signed [31:0] idx;
                idx = (h1h >>> (FH - SIGF)) + 32'sd2048;
                sg_idx <= idx < 0 ? 12'd0 : idx > 4095 ? 12'd4095 : 12'(idx);
                a_h1[18] <= h1h;
                a_h3[18] <= y32s;
                a_row[18] <= row17[8:1];
                av[18] <= 1'b1;
            end
        end
        for (int i = 19; i <= 22; i++) begin
            av[i] <= av[i-1];
            a_row[i] <= a_row[i-1];
        end
        a_h1[19] <= a_h1[18];
        a_h1[20] <= a_h1[19];
        a_h3[19] <= a_h3[18];
        a_h3[20] <= a_h3[19];
        a_h3[21] <= a_h3[20];
        s21 <= 34'((64'(a_h1[20]) * $signed({1'b0, sig_q}) + 64'sd32768) >>> 16);
        p22 <= 66'(s21) * 66'(a_h3[21]);
        if (av[22]) hbuf[a_row[22]] <= hb22;
        if (rst) for (int i = 0; i < 192; i++) hbuf[i] <= 32'sd0;
    end

    // running OR of |hb| for the W2 input shift
    always_ff @(posedge clk)
        if (phase == P_NOR) orh <= 32'd0;
        else if (av[22]) orh <= orh | abs32(hb22);

    // attention normalization: out = acc / sum, one head per clock
    logic        nav1, nav2, nav3, nav4;
    logic [2:0]  na_h1, na_h2, na_h3, na_h4;
    logic [4:0]  na_e1;
    logic signed [41:0] na_o1[8];
    logic signed [17:0] na_q2[8], na_q3[8];
    logic signed [34:0] na_p4[8];
    always_ff @(posedge clk) begin
        logic [5:0] e;
        logic [23:0] ms;
        nav1 <= na_iss;
        e = nbits({16'd0, ssum[cnt[2:0]]}) - 6'd1;
        ms = ssum[cnt[2:0]] >> (e - 6'd15);
        na_idx <= ms[14:5];
        na_e1 <= 5'(e);
        na_h1 <= cnt[2:0];
        for (int d = 0; d < 8; d++) na_o1[d] <= acc[{cnt[2:0], 3'(d)}];
        nav2 <= nav1;
        na_h2 <= na_h1;
        for (int d = 0; d < 8; d++)
            na_q2[d] <= 18'((na_o1[d] + (42'sd1 <<< (na_e1 - 1))) >>> na_e1);
        nav3 <= nav2;
        na_h3 <= na_h2;
        na_q3 <= na_q2;
        nav4 <= nav3;
        na_h4 <= na_h3;
        for (int d = 0; d < 8; d++) na_p4[d] <= na_q3[d] * $signed({1'b0, rcp_q});
        if (rst) {nav1, nav2, nav3, nav4} <= 4'd0;
    end

    // x and vin writers
    wire emb_load = phase == P_EMB && sub == 3'd3;
    always_ff @(posedge clk) begin
        if (emb_load)
            for (int j = 0; j < 64; j++) x[j] <= 32'($signed(edata[16*j+:16])) <<< (FX - F_EMB);
        else if (mm17 && dst17 == D_RES)
            x[row17[5:0]] <= sat32(64'(x[row17[5:0]]) + 64'(y17));
    end
    always_ff @(posedge clk) begin
        if (phase == P_NOR)
            for (int i = 0; i < 64; i++) vin[i] <= x[i];
        else if (nav4)
            for (int d = 0; d < 8; d++) vin[{na_h4, 3'(d)}] <= 32'(sat16((64'(na_p4[d]) + 64'sd32768) >>> 16));
    end

    // ------------------------------------------------------------ retire count
    wire ret_a = mm17 && !(dst17 == D_QKV && row17 < 96 && row17[0]) && !(dst17 == D_ACT && row17[0]);
    wire ret_b = rv18 || av[22];
    wire ret_c = (vld[13] && tg[13].kind == K_SC) || (vld[17] && tg[17].kind == K_SS) ||
                 (vld[10] && tg[10].kind == K_AV) || nav4;
    wire [1:0] ret_n = 2'(ret_a) + 2'(ret_b) + 2'(ret_c);
    wire phase_done = !issuing && inflight == 0;

    logic [31:0] or_abs_x;
    always_comb begin
        or_abs_x = 32'd0;
        for (int i = 0; i < 64; i++) or_abs_x = or_abs_x | abs32(x[i]);
    end

    // ------------------------------------------------------------ sequencer
    task automatic start_issue(input phase_t ph, input logic [9:0] mx);
        phase <= ph;
        cnt <= 10'd0;
        cnt_max <= mx;
        issuing <= 1'b1;
    endtask

    always_ff @(posedge clk) begin
        logic [8:0] nxt;
        tok_valid <= 1'b0;
        done <= 1'b0;
        if (cyc_en) ncycles <= ncycles + 32'd1;
        if (issuing) begin
            if (cnt == cnt_max) issuing <= 1'b0;
            cnt <= cnt + 10'd1;
            if (phase == P_W2) begin
                if (w2ch == 2'd2) begin w2ch <= 2'd0; w2row <= w2row + 8'd1; end
                else w2ch <= w2ch + 2'd1;
            end
        end
        inflight <= inflight + 10'(iss_v && iss.last) + 10'(na_iss) - 10'(ret_n);

        case (phase)
            P_IDLE: if (start) begin
                psel <= prompt_sel;
                typed <= prompt_typed;
                tp_addr <= 6'd0;
                steps_r <= steps;
                busy <= 1'b1;
                pr_addr <= {prompt_sel, 5'd0};
                sub <= 3'd0;
                cyc_en <= 1'b0;
                ncycles <= 32'd0;
                phase <= P_START;
            end
            P_START: begin
                sub <= sub + 3'd1;
                if (sub == 3'd3) begin
                    token <= typed ? tp_tok : pdata[8:0];
                    pos <= 9'd0;
                    sub <= 3'd0;
                    phase <= P_EMB;
                end
            end
            P_EMB: begin
                sub <= sub + 3'd1;
                case (sub)
                    3'd0: begin
                        emb_addr <= token;
                        rope_addr <= {pos[7:0], 2'd0};
                        pr_addr <= {psel, 5'(pos + 9'd1)};
                        tp_addr <= 6'(pos + 9'd1);
                    end
                    3'd1: rope_addr <= {pos[7:0], 2'd1};
                    3'd2: rope_addr <= {pos[7:0], 2'd2};
                    3'd3: begin
                        rope_addr <= {pos[7:0], 2'd3};
                        // the prompt's next token, or 0 once the model takes over: a prompt
                        // in ROM has up to 32 tokens, a typed one up to 64
                        if (typed) pnext <= pos + 9'd1 < 9'd64 ? tp_tok : 9'd0;
                        else pnext <= pos + 9'd1 < 9'd32 ? pdata[8:0] : 9'd0;
                        cs[0] <= rdata;
                    end
                    3'd4: cs[1] <= rdata;
                    3'd5: cs[2] <= rdata;
                    default: begin
                        cs[3] <= rdata;
                        layer <= 3'd0;
                        nsel <= 2'd0;
                        phase <= P_NOR;
                    end
                endcase
            end
            P_NOR: begin  // x -> vin happens in the vin writer
                orv <= or_abs_x;
                phase <= P_NSH;
            end
            P_NSH: begin
                sh_cur <= bfp_shift(orv);
                qsrc <= 1'b0;
                if (nsel == 2'd2) begin
                    o_rm <= 17'd65536; o_re <= 8'sd16; o_fxin <= 8'sd0; o_fout <= 8'(SE_BASE);
                    start_issue(P_CLS, 10'd511);
                end else start_issue(P_NSS, 10'd0);
            end
            P_NSS: begin
                eps_cur <= eps_tab[sh_cur];
                if (phase_done) begin
                    o_rm <= n_rm;
                    o_re <= n_re;
                    o_fxin <= 8'sd16 - 8'(sh_cur);
                    if (nsel == 2'd0) start_issue(P_QKV, 10'd127);
                    else begin
                        o_fout <= 8'(FH);
                        start_issue(P_W13, 10'd343);
                    end
                end
            end
            P_QKV: if (phase_done) phase <= P_KVW;
            P_KVW: begin  // the K/V write happens this clock
                ssh <= fq + fk - 5'(FE);
                start_issue(P_ATT1, 10'(pos));
            end
            P_ATT1: if (phase_done) start_issue(P_ATT2, 10'(pos));
            P_ATT2: if (phase_done) start_issue(P_ATTN, 10'd7);
            P_ATTN: if (phase_done) begin
                o_rm <= 17'd65536; o_re <= 8'sd16; o_fxin <= 8'(fv); o_fout <= 8'(FX);
                qsrc <= 1'b0;
                sh_cur <= 5'd0;
                start_issue(P_WO, 10'd63);
            end
            P_WO: if (phase_done) begin nsel <= 2'd1; phase <= P_NOR; end
            P_W13: if (phase_done) phase <= P_HB;
            P_HB: begin
                sh_cur <= bfp_shift(orh);
                qsrc <= 1'b1;
                o_rm <= 17'd65536; o_re <= 8'sd16; o_fxin <= 8'(FH) - 8'(bfp_shift(orh)); o_fout <= 8'(FX);
                w2row <= 8'd0;
                w2ch <= 2'd0;
                start_issue(P_W2, 10'd191);
            end
            P_W2: if (phase_done) begin
                if (layer == 3'd4) nsel <= 2'd2;
                else begin layer <= layer + 3'd1; nsel <= 2'd0; end
                phase <= P_NOR;
            end
            P_CLS: if (phase_done) phase <= P_NEXT;
            P_NEXT: begin
                nxt = pnext != 9'd0 ? pnext : bidx;
                pos <= pos + 9'd1;
                if (pos == 9'd0) begin cyc_en <= 1'b1; ncycles <= 32'd0; end
                if (nxt == 9'd1) phase <= P_DONE;
                else begin
                    tok_valid <= 1'b1;
                    tok_id <= nxt;
                    tok_after_bos <= token == 9'd1;
                    tok_prompt <= pnext != 9'd0;
                    token <= nxt;
                    if (pos + 9'd1 == steps_r) phase <= P_DONE;
                    else begin sub <= 3'd0; phase <= P_EMB; end
                end
            end
            P_DONE: begin
                ntok <= pos - 9'd1;
                done <= 1'b1;
                busy <= 1'b0;
                cyc_en <= 1'b0;
                phase <= P_IDLE;
            end
            default: phase <= P_IDLE;
        endcase

        if (rst) begin
            phase <= P_IDLE;
            busy <= 1'b0;
            issuing <= 1'b0;
            inflight <= 10'd0;
            cyc_en <= 1'b0;
            ncycles <= 32'd0;
            ntok <= 9'd0;
        end
    end
endmodule

`default_nettype wire
