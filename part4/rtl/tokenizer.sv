// tokenizer.sv - turns a typed prompt into tokens the way llama2.c's encode()
// does, so the board reads what you type exactly as llama2.c would.
//
// encode() starts from BOS, a space, and one token per character (a character
// the vocabulary doesn't have becomes its byte's token). Then, again and again,
// it merges the adjacent pair whose merged token has the best score, the
// leftmost on a tie, until no pair merges. Here the list of single-character
// tokens builds up as you type, and the merging runs when you press Enter: at
// most a few hundred microseconds.
//
// fxmodel.c writes the tables. tokmap.hex gives each token a row (as a pair's
// left token) and a column (as its right token); merges.hex holds the merged
// token for each row and column. With this vocabulary a lower merged id always
// has a higher score (fxmodel.c checks), so the best pair is the lowest id.
`default_nettype none

module tokenizer #(
    parameter MEM = "mem/"
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        clear,      // start an empty line
    input  wire        put,        // add character ch, 0x20-0x7e (62 at most)
    input  wire  [7:0] ch,
    input  wire        back,       // take the last character off
    input  wire        go,         // merge
    output wire        busy,       // still merging
    input  wire  [5:0] rd_addr,    // the engine reads token rd_addr ...
    output logic [8:0] rd_tok      // ... here two clocks later; 0 past the last token
);
`include "tokenizer.vh"
    localparam int N = 64;         // BOS, the space and 62 characters

    logic [8:0] t[0:N-1];
    logic [6:0] n;                 // tokens in t: 2..64

    logic [8:0] rd1;
    always_ff @(posedge clk) begin
        rd1 <= 7'(rd_addr) < n ? t[rd_addr] : 9'd0;
        rd_tok <= rd1;
    end

    // ---------------------------------------------------------- tables
    logic [8:0]  map_a_addr, map_b_addr;
    logic [15:0] map_a, map_b;     // {row valid, row[5:0], column valid, column[6:0]}
    rom2_dp #(.W(16), .D(512), .FILE({MEM, "tokmap.hex"})) u_map (
        .clk(clk), .addr_a(map_a_addr), .addr_b(map_b_addr), .q_a(map_a), .q_b(map_b));
    logic [11:0] mg_addr;
    logic [7:0]  mg_q;             // merged token - 256, 0 if the pair doesn't merge
    rom2 #(.W(8), .D(4096), .FILE({MEM, "merges.hex"})) u_mg (.clk(clk), .addr(mg_addr), .q(mg_q));

    // ---------------------------------------------------------- merging
    typedef enum logic [2:0] { T_IDLE, T_PAIR, T_MAPW, T_MGW, T_NEXT, T_MERGE } tstate_t;
    tstate_t    st;
    logic [5:0] i, bi;             // the pair (i, i+1) being looked up; the best pair so far
    logic [7:0] best;              // its merged token - 256; 0 for none yet
    logic [1:0] w;                 // clocks left until a table's answer is there

    assign busy = st != T_IDLE;

    always_ff @(posedge clk) begin
        case (st)
            T_IDLE:
                if (clear) begin
                    t[0] <= 9'd1;  // BOS
                    t[1] <= TZ_SPACE;
                    n <= 7'd2;
                end else if (put) begin
                    if (n < 7'(N)) begin
                        t[n[5:0]] <= TZ_C2T[9 * (int'(ch) - 32) +: 9];
                        n <= n + 7'd1;
                    end
                end else if (back) begin
                    if (n > 7'd2) n <= n - 7'd1;
                end else if (go) begin
                    i <= 6'd0;
                    best <= 8'd0;
                    st <= T_PAIR;
                end
            T_PAIR: begin  // look up both tokens of the pair
                map_a_addr <= t[i];
                map_b_addr <= t[i + 6'd1];
                w <= 2'd2;
                st <= T_MAPW;
            end
            T_MAPW:
                if (w != 2'd0) w <= w - 2'd1;
                else if (map_a[14] && map_b[7]) begin  // both can be in a pair: look up the pair
                    mg_addr <= 12'(map_a[13:8] * TZ_NCOL + map_b[6:0]);
                    w <= 2'd2;
                    st <= T_MGW;
                end else st <= T_NEXT;
            T_MGW:
                if (w != 2'd0) w <= w - 2'd1;
                else begin
                    if (mg_q != 8'd0 && (best == 8'd0 || mg_q < best)) begin  // < : the leftmost wins a tie
                        best <= mg_q;
                        bi <= i;
                    end
                    st <= T_NEXT;
                end
            T_NEXT:
                if (7'(i) + 7'd2 == n) st <= T_MERGE;  // that was the last pair
                else begin
                    i <= i + 6'd1;
                    st <= T_PAIR;
                end
            T_MERGE:
                if (best == 8'd0) st <= T_IDLE;  // nothing merges: done
                else begin
                    t[bi] <= {1'b1, best};
                    for (int k = 0; k < N - 1; k++)
                        if (k > int'(bi)) t[k] <= t[k + 1];
                    n <= n - 7'd1;
                    i <= 6'd0;
                    best <= 8'd0;
                    st <= T_PAIR;
                end
            default: st <= T_IDLE;
        endcase
        if (rst) begin
            st <= T_IDLE;
            t[0] <= 9'd1;
            t[1] <= TZ_SPACE;
            n <= 7'd2;
        end
    end
endmodule

`default_nettype wire
