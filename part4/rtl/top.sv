// top.sv - Atum A3 Nano board top for the logic-only LLM.
//
//   CLOCK0_50  50 MHz board clock -> PLL -> 100 MHz
//   KEY[0]     write another story (SW[1:0] picks the prompt)
//   LED[0]     on while the engine is thinking
//   LED[1]     on while text is still going out over JTAG
//   LED[2]     heartbeat (the clock is running)
//   LED[3]     on once a story has finished
// The story appears in juart-terminal; a story also starts on its own at power-up.
`default_nettype none

module top (
    input  wire       CLOCK0_50,
    input  wire [1:0] KEY,
    input  wire [1:0] SW,
    output wire [3:0] LED
);
    localparam MEM = "../mem/";

    // ---------------------------------------------------------- clock + reset
    wire ninit_done, clk, locked;
    reset_release u_reset_release (.ninit_done(ninit_done));
    pll u_pll (.refclk(CLOCK0_50), .rst(ninit_done), .outclk_0(clk), .locked(locked));

    logic [2:0] rst_sync = 3'b111;
    always_ff @(posedge clk or negedge locked)
        if (!locked) rst_sync <= 3'b111;
        else rst_sync <= {rst_sync[1:0], 1'b0};
    wire rst = rst_sync[2];

    // buttons and switches are not in step with the clock: synchronize them
    logic [3:0] in1 = 4'b0011, in2 = 4'b0011;
    always_ff @(posedge clk) begin
        in1 <= {SW, KEY};
        in2 <= in1;
    end
    wire key0 = ~in2[0];
    wire [1:0] sw = in2[3:2];

    // ---------------------------------------------------------- engine
    logic        start, busy, tok_valid, tok_after_bos, done, pr_busy;
    logic [8:0]  tok_id, ntok;
    logic [31:0] ncycles;

    llm_engine #(.MEM(MEM)) u_engine (
        .clk(clk), .rst(rst), .start(start), .prompt_sel(sw), .steps(9'd256),
        .busy(busy), .tok_valid(tok_valid), .tok_id(tok_id), .tok_after_bos(tok_after_bos),
        .done(done), .ntok(ntok), .ncycles(ncycles));

    // start once after reset, then on each KEY[0] press when idle
    logic        auto = 1'b1, key0_d;
    logic [19:0] hold;
    always_ff @(posedge clk) begin
        start <= 1'b0;
        key0_d <= key0;
        if (rst) begin
            auto <= 1'b1;
            hold <= 20'd0;
        end else if (!busy && !pr_busy && !start) begin
            if (auto) begin
                hold <= hold + 20'd1;
                if (&hold) begin  // ~10 ms after reset
                    auto <= 1'b0;
                    start <= 1'b1;
                end
            end else if (key0 && !key0_d) start <= 1'b1;
        end
    end

    // ---------------------------------------------------------- text out
    logic        av_cs, av_addr, av_rd_n, av_wr_n, av_wait;
    logic [31:0] av_wdata, av_rdata;

    printer #(.MEM(MEM)) u_printer (
        .clk(clk), .rst(rst), .tok_valid(tok_valid), .tok_id(tok_id), .tok_after_bos(tok_after_bos),
        .story_done(done), .ntok(ntok), .ncycles(ncycles), .busy(pr_busy),
        .av_chipselect(av_cs), .av_address(av_addr), .av_read_n(av_rd_n), .av_write_n(av_wr_n),
        .av_writedata(av_wdata), .av_readdata(av_rdata), .av_waitrequest(av_wait));

    jtag_uart u_jtag_uart (
        .clk(clk), .rst_n(~rst), .av_chipselect(av_cs), .av_address(av_addr), .av_read_n(av_rd_n),
        .av_readdata(av_rdata), .av_write_n(av_wr_n), .av_writedata(av_wdata),
        .av_waitrequest(av_wait), .av_irq());

    // ---------------------------------------------------------- LEDs (active-low)
    logic [25:0] beat;
    logic        finished;
    always_ff @(posedge clk) begin
        beat <= beat + 26'd1;
        if (rst || start) finished <= 1'b0;
        else if (done) finished <= 1'b1;
    end
    assign LED = ~{finished, beat[25], pr_busy, busy};
endmodule

`default_nettype wire
