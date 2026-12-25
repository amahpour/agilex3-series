// llm_mem.sv - memories for the LLM engine. All reads take two clocks
// (registered address, registered output) so they map onto M20K blocks.
`default_nettype none

module rom2 #(
    parameter int W = 8,
    parameter int D = 256,
    parameter FILE = "",
    parameter bit BIN = 1'b0  // FILE holds binary digits: for widths that aren't whole hex digits
) (
    input  wire                 clk,
    input  wire [$clog2(D)-1:0] addr,
    output logic [W-1:0]        q
);
    logic [W-1:0] mem[0:D-1];
    if (BIN) begin : g_bin
        initial $readmemb(FILE, mem);
    end else begin : g_hex
        initial $readmemh(FILE, mem);
    end
    logic [W-1:0] q1;
    always_ff @(posedge clk) begin
        q1 <= mem[addr];
        q  <= q1;
    end
endmodule

// two read ports on one table (one M20K in true dual-port mode)
module rom2_dp #(
    parameter int W = 8,
    parameter int D = 256,
    parameter FILE = ""
) (
    input  wire                 clk,
    input  wire [$clog2(D)-1:0] addr_a,
    input  wire [$clog2(D)-1:0] addr_b,
    output logic [W-1:0]        q_a,
    output logic [W-1:0]        q_b
);
    logic [W-1:0] mem[0:D-1];
    initial $readmemh(FILE, mem);
    logic [W-1:0] qa1, qb1;
    always_ff @(posedge clk) begin
        qa1 <= mem[addr_a];
        qb1 <= mem[addr_b];
        q_a <= qa1;
        q_b <= qb1;
    end
endmodule

// simple dual-port RAM: one write port, one read port
module ram2 #(
    parameter int W = 8,
    parameter int D = 256
) (
    input  wire                 clk,
    input  wire                 we,
    input  wire [$clog2(D)-1:0] waddr,
    input  wire [W-1:0]         wdata,
    input  wire [$clog2(D)-1:0] raddr,
    output logic [W-1:0]        q
);
    // never read and written at the same address in the same clock
    (* ramstyle = "M20K, no_rw_check" *) logic [W-1:0] mem[0:D-1];
    logic [W-1:0] q1;
    always_ff @(posedge clk)
        if (we) mem[waddr] <= wdata;
    always_ff @(posedge clk) begin
        q1 <= mem[raddr];
        q  <= q1;
    end
endmodule

`default_nettype wire
