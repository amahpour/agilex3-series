// top.sv - Atum A3 Nano board top for the logic-only LLM.
//
//   CLOCK0_50  50 MHz board clock -> PLL -> 100 MHz
//   KEY[0]     write a story from one of the 512 prompts in ROM, picked at random
//   LED[0]     on while the engine is thinking
//   LED[1]     on while a story is under way (until the next "Prompt: ")
//   LED[2]     heartbeat (the clock is running)
//   LED[3]     on once a story has finished
// The rest happens in juart-terminal: a story from prompt 0, "Once upon a time",
// starts on its own at power-up; after it, type a prompt and press Enter.
`default_nettype none

module top (
    input  wire       CLOCK0_50,
    input  wire [1:0] KEY,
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

    // the buttons are not in step with the clock: synchronize them
    logic [1:0] in1 = 2'b11, in2 = 2'b11;
    logic       key0_d;
    always_ff @(posedge clk) begin
        in1 <= KEY;
        in2 <= in1;
        key0_d <= ~in2[0];
    end
    wire key_go = ~in2[0] && !key0_d;  // KEY0 went down (the console ignores bounces)

    // a counter that wraps every 5 microseconds: its value when KEY0 goes down
    // can't be timed by a hand, so it picks the prompt at random
    logic [8:0] rnd = 9'd0;
    always_ff @(posedge clk) rnd <= rnd + 9'd1;

    // the story at power-up: ~10 ms after reset
    logic        auto_go, auto_done;
    logic [19:0] hold;
    always_ff @(posedge clk) begin
        auto_go <= 1'b0;
        if (rst) begin
            auto_done <= 1'b0;
            hold <= 20'd0;
        end else if (!auto_done) begin
            hold <= hold + 20'd1;
            if (&hold) begin
                auto_done <= 1'b1;
                auto_go <= 1'b1;
            end
        end
    end

    // ---------------------------------------------------------- engine
    logic        start, typed, busy, tok_valid, tok_after_bos, tok_prompt, done, con_busy;
    logic [8:0]  psel, tok_id, ntok, tp_tok;
    logic [5:0]  tp_addr;
    logic [31:0] ncycles;

    llm_engine #(.MEM(MEM)) u_engine (
        .clk(clk), .rst(rst), .start(start), .prompt_sel(psel), .prompt_typed(typed),
        .tp_addr(tp_addr), .tp_tok(tp_tok), .steps(9'd256),
        .busy(busy), .tok_valid(tok_valid), .tok_id(tok_id), .tok_after_bos(tok_after_bos), .tok_prompt(tok_prompt),
        .done(done), .ntok(ntok), .ncycles(ncycles));

    // ---------------------------------------------------------- typed prompts
    logic       tz_clear, tz_put, tz_back, tz_go, tz_busy;
    logic [7:0] tz_ch;

    tokenizer #(.MEM(MEM)) u_tokenizer (
        .clk(clk), .rst(rst), .clear(tz_clear), .put(tz_put), .ch(tz_ch), .back(tz_back), .go(tz_go),
        .busy(tz_busy), .rd_addr(tp_addr), .rd_tok(tp_tok));

    // ---------------------------------------------------------- terminal
    logic        av_cs, av_addr, av_rd_n, av_wr_n, av_wait;
    logic [31:0] av_wdata, av_rdata;

    console #(.MEM(MEM)) u_console (
        .clk(clk), .rst(rst), .auto_go(auto_go), .key_go(key_go), .rnd(rnd),
        .start(start), .psel(psel), .typed(typed), .eng_busy(busy),
        .tok_valid(tok_valid), .tok_id(tok_id), .tok_after_bos(tok_after_bos), .tok_prompt(tok_prompt),
        .story_done(done), .ntok(ntok), .ncycles(ncycles), .busy(con_busy),
        .tz_clear(tz_clear), .tz_put(tz_put), .tz_back(tz_back), .tz_go(tz_go), .tz_ch(tz_ch), .tz_busy(tz_busy),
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
    assign LED = ~{finished, beat[25], con_busy, busy};
endmodule

`default_nettype wire
