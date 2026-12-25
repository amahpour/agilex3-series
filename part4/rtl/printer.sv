// printer.sv - turns token ids into text on the JTAG UART.
//
// The engine drops each token into a FIFO deep enough for a whole story, so it
// never waits for the (slow) JTAG link. This module drains the FIFO, looks up
// each token's bytes in a table, and writes them to the JTAG UART one at a
// time, checking that the UART has room first. Each story starts with a
// "Prompt: ..." line: the printer prints the prompt's tokens, then goes back
// in the FIFO and prints the whole story from its first token. When the story
// is over it prints the speed the way llama2.c does: "achieved tok/s: N".
`default_nettype none

module printer #(
    parameter MEM = "mem/",
    parameter int CLK_HZ = 100_000_000
) (
    input  wire         clk,
    input  wire         rst,
    // from the engine
    input  wire         tok_valid,
    input  wire  [8:0]  tok_id,
    input  wire         tok_after_bos,
    input  wire         tok_prompt,     // token came from the prompt
    input  wire         story_done,     // pulse
    input  wire  [8:0]  ntok,
    input  wire  [31:0] ncycles,
    output logic        busy,           // still printing
    // JTAG UART (Avalon-MM)
    output logic        av_chipselect,
    output logic        av_address,
    output logic        av_read_n,
    output logic        av_write_n,
    output logic [31:0] av_writedata,
    input  wire  [31:0] av_readdata,
    input  wire         av_waitrequest
);
    // ---------------------------------------------------------- token FIFO
    (* ramstyle = "M20K, no_rw_check" *) logic [10:0] fifo[0:511];
    logic [8:0] wp, rp, rp0;
    logic [10:0] fifo_q;
    always_ff @(posedge clk)
        if (tok_valid) fifo[wp] <= {tok_prompt, tok_after_bos, tok_id};
    always_ff @(posedge clk)
        fifo_q <= fifo[rp];
    wire fifo_empty = wp == rp;

    // ---------------------------------------------------------- tables
    logic [12:0] ts_addr;
    logic [7:0]  ts_q;
    rom2 #(.W(8), .D(8192), .FILE({MEM, "tokstr.hex"})) u_ts (.clk(clk), .addr(ts_addr), .q(ts_q));

    // fixed text: the prompt label (bytes 0-8) and the closing message (9-88),
    // whose first byte also ends the prompt line; bytes 1-4 stand for the four numbers
    localparam int MSGLEN = 89;
    localparam logic [8*MSGLEN-1:0] MSG = "\nPrompt: \n\nachieved tok/s: \001\n(\002 tokens in \003 clock cycles at 100 MHz, \004 cycles per token)\n";

    // ---------------------------------------------------------- divider
    // 64 / 32 bit restoring divider, one quotient bit per clock
    logic        dv_start, dv_busy;
    logic [63:0] dv_n, dv_q;
    logic [31:0] dv_d;
    logic [32:0] dv_r;
    logic [6:0]  dv_i;
    always_ff @(posedge clk) begin
        if (dv_start) begin
            dv_q <= dv_n;
            dv_r <= 33'd0;
            dv_i <= 7'd64;
            dv_busy <= 1'b1;
        end else if (dv_busy) begin
            logic [32:0] t;
            t = {dv_r[31:0], dv_q[63]};
            if (t >= {1'b0, dv_d}) begin
                dv_r <= t - {1'b0, dv_d};
                dv_q <= {dv_q[62:0], 1'b1};
            end else begin
                dv_r <= t;
                dv_q <= {dv_q[62:0], 1'b0};
            end
            dv_i <= dv_i - 7'd1;
            if (dv_i == 7'd1) dv_busy <= 1'b0;
        end
        if (rst) dv_busy <= 1'b0;
    end

    // ---------------------------------------------------------- sequencer
    typedef enum logic [4:0] {
        S_IDLE, S_FIFO, S_FIFO2, S_TOK, S_TOKW, S_TOKB,
        S_DIV1, S_DIV1W, S_DIV2, S_DIV2W, S_MSG, S_NUM, S_DIGIT, S_DIGITW, S_PUTNUM,
        S_PUT, S_RDCTL, S_WRDATA, S_REWIND
    } state_t;
    state_t      st, ret, mret;
    // where the printer is in a story: not started, printing the prompt line, printing the story
    typedef enum logic [1:0] { PM_NONE, PM_PROMPT, PM_STORY } pmode_t;
    pmode_t      pmode;
    logic [6:0]  mend;
    logic        after_bos, pending;
    logic [8:0]  tok;
    logic [3:0]  c, wait_n;
    logic [7:0]  ch;
    logic [6:0]  mi;
    logic [31:0] num[1:4];
    logic [31:0] nv;
    logic [3:0]  ndig;
    logic [3:0]  digits[0:9];
    wire  [7:0]  mb = MSG[8*(MSGLEN-1-int'(mi))+:8];  // message byte mi

    assign busy = st != S_IDLE || !fifo_empty || pending || story_done;

    always_ff @(posedge clk) begin
        dv_start <= 1'b0;
        if (story_done) pending <= 1'b1;
        if (tok_valid) wp <= wp + 9'd1;
        case (st)
            S_IDLE:
                if (!fifo_empty) st <= S_FIFO;
                else if (pending) begin
                    if (pmode == PM_PROMPT) begin  // the story ended with the prompt
                        mi <= 7'd9; mend <= 7'd10; mret <= S_REWIND;
                        st <= S_MSG;
                    end else begin
                        pending <= 1'b0;
                        pmode <= PM_NONE;
                        st <= S_DIV1;
                    end
                end
            S_FIFO: st <= S_FIFO2;  // fifo_q is ready next clock
            S_FIFO2: begin
                {after_bos, tok} <= fifo_q[9:0];
                rp <= rp + 9'd1;
                c <= 4'd0;
                if (fifo_q[9] && pmode == PM_NONE) begin
                    // a story's first token: print "Prompt: " and then the prompt's tokens
                    rp0 <= rp;
                    pmode <= PM_PROMPT;
                    mi <= 7'd0; mend <= 7'd9; mret <= S_TOK;
                    st <= S_MSG;
                end else if (pmode == PM_PROMPT && !fifo_q[10]) begin
                    // the model's first token: end the prompt line, go back and print the story
                    mi <= 7'd9; mend <= 7'd10; mret <= S_REWIND;
                    st <= S_MSG;
                end else st <= S_TOK;
            end
            S_REWIND: begin
                rp <= rp0;
                pmode <= PM_STORY;
                st <= S_IDLE;
            end
            S_TOK: begin
                ts_addr <= {tok, c};
                wait_n <= 4'd3;
                st <= S_TOKW;
            end
            S_TOKW: begin
                wait_n <= wait_n - 4'd1;
                if (wait_n == 4'd1) st <= S_TOKB;
            end
            S_TOKB:
                if (ts_q == 8'd0) st <= S_IDLE;
                else begin
                    c <= c + 4'd1;
                    if (c == 4'd0 && after_bos && ts_q == " ") st <= S_TOK;  // llama2.c drops this space
                    else begin
                        ch <= ts_q;
                        ret <= S_TOK;
                        st <= S_PUT;
                    end
                end
            // tok/s = ntok * CLK_HZ / ncycles and cycles/token = ncycles / ntok
            S_DIV1: begin
                num[2] <= 32'(ntok);
                num[3] <= ncycles;
                dv_n <= 64'(ntok) * 64'(CLK_HZ);
                dv_d <= ncycles == 0 ? 32'd1 : ncycles;
                dv_start <= 1'b1;
                st <= S_DIV1W;
            end
            S_DIV1W:
                if (!dv_start && !dv_busy) begin
                    num[1] <= dv_q[31:0];
                    st <= S_DIV2;
                end
            S_DIV2: begin
                dv_n <= 64'(ncycles);
                dv_d <= ntok == 0 ? 32'd1 : 32'(ntok);
                dv_start <= 1'b1;
                st <= S_DIV2W;
            end
            S_DIV2W:
                if (!dv_start && !dv_busy) begin
                    num[4] <= dv_q[31:0];
                    mi <= 7'd9; mend <= 7'd89; mret <= S_IDLE;
                    st <= S_MSG;
                end
            S_MSG:
                if (mi == mend) st <= mret;
                else begin
                    ch <= mb;
                    mi <= mi + 7'd1;
                    if (mb >= 8'd1 && mb <= 8'd4) begin
                        nv <= num[mb[2:0]];
                        ndig <= 4'd0;
                        st <= S_DIGIT;
                    end else begin
                        ret <= S_MSG;
                        st <= S_PUT;
                    end
                end
            // number -> decimal digits, least significant first
            S_DIGIT: begin
                dv_n <= 64'(nv);
                dv_d <= 32'd10;
                dv_start <= 1'b1;
                st <= S_DIGITW;
            end
            S_DIGITW:
                if (!dv_start && !dv_busy) begin
                    digits[ndig] <= dv_r[3:0];
                    ndig <= ndig + 4'd1;
                    nv <= dv_q[31:0];
                    st <= dv_q == 64'd0 ? S_PUTNUM : S_DIGIT;
                end
            S_PUTNUM:
                if (ndig == 4'd0) st <= S_MSG;
                else begin
                    ch <= 8'h30 + 8'(digits[ndig-4'd1]);
                    ndig <= ndig - 4'd1;
                    ret <= S_PUTNUM;
                    st <= S_PUT;
                end
            // write ch to the UART once it has room
            S_PUT: begin
                av_chipselect <= 1'b1;
                av_address <= 1'b1;  // control register: write space in bits 31:16
                av_read_n <= 1'b0;
                st <= S_RDCTL;
            end
            S_RDCTL:
                if (!av_waitrequest) begin
                    av_read_n <= 1'b1;
                    if (av_readdata[31:16] == 16'd0) av_chipselect <= 1'b0;  // full: ask again
                    else begin
                        av_address <= 1'b0;
                        av_write_n <= 1'b0;
                        av_writedata <= {24'd0, ch};
                    end
                    st <= av_readdata[31:16] == 16'd0 ? S_PUT : S_WRDATA;
                end
            S_WRDATA:
                if (!av_waitrequest) begin
                    av_chipselect <= 1'b0;
                    av_write_n <= 1'b1;
                    st <= ret;
                end
            default: st <= S_IDLE;
        endcase
        if (rst) begin
            st <= S_IDLE;
            wp <= 9'd0;
            rp <= 9'd0;
            pending <= 1'b0;
            pmode <= PM_NONE;
            av_chipselect <= 1'b0;
            av_read_n <= 1'b1;
            av_write_n <= 1'b1;
        end
    end
endmodule

`default_nettype wire
