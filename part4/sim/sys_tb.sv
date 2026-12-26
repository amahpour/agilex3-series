// sys_tb.sv - engine + tokenizer + console + a model of the JTAG UART; prints
// exactly what juart-terminal would show. `go` presses KEY0, and `psel` stands
// in for the random count, so the C++ side picks the prompt.
`default_nettype none
module sys_tb (input wire clk, input wire rst, input wire go, input wire [8:0] psel, output wire idle);
    logic start, typed, tok_valid, tok_after_bos, tok_prompt, done, busy, con_busy;
    logic [8:0] sel, tok_id, ntok, tp_tok;
    logic [5:0] tp_addr;
    logic [31:0] ncycles;
    llm_engine #(.MEM("mem/")) u_engine (.clk(clk), .rst(rst), .start(start), .prompt_sel(sel), .prompt_typed(typed),
        .tp_addr(tp_addr), .tp_tok(tp_tok), .steps(9'd256), .busy(busy), .tok_valid(tok_valid), .tok_id(tok_id),
        .tok_after_bos(tok_after_bos), .tok_prompt(tok_prompt), .done(done), .ntok(ntok), .ncycles(ncycles));
    logic tz_clear, tz_put, tz_back, tz_go, tz_busy;
    logic [7:0] tz_ch;
    tokenizer #(.MEM("mem/")) u_tokenizer (.clk(clk), .rst(rst), .clear(tz_clear), .put(tz_put), .ch(tz_ch),
        .back(tz_back), .go(tz_go), .busy(tz_busy), .rd_addr(tp_addr), .rd_tok(tp_tok));
    logic cs, addr, rd_n, wr_n;
    logic [31:0] wdata, rdata;
    logic wait_r;
    console #(.MEM("mem/")) u_console (.clk(clk), .rst(rst), .auto_go(1'b0), .key_go(go), .rnd(psel),
        .start(start), .psel(sel), .typed(typed), .eng_busy(busy), .tok_valid(tok_valid), .tok_id(tok_id),
        .tok_after_bos(tok_after_bos), .tok_prompt(tok_prompt), .story_done(done), .ntok(ntok), .ncycles(ncycles),
        .busy(con_busy), .tz_clear(tz_clear), .tz_put(tz_put), .tz_back(tz_back), .tz_go(tz_go), .tz_ch(tz_ch),
        .tz_busy(tz_busy), .av_chipselect(cs), .av_address(addr), .av_read_n(rd_n), .av_write_n(wr_n),
        .av_writedata(wdata), .av_readdata(rdata), .av_waitrequest(wait_r));
    // UART model: same handshake as altera_avalon_jtag_uart, 64-byte FIFO drained every 40 clocks; no keys
    int used = 0, drain = 0;
    always_ff @(posedge clk) begin
        if (rst) begin wait_r <= 1'b1; used = 0; end
        else begin
            wait_r <= ~(cs & (~rd_n | ~wr_n) & wait_r);
            if (cs & ~wr_n & wait_r) begin
                if (used >= 64) $display("\nUART OVERFLOW");
                $write("%c", wdata[7:0]);
                used = used + 1;
            end
            if (cs & ~rd_n & wait_r) rdata <= addr ? {16'(64 - used), 16'd0} : 32'd0;
            drain = drain + 1;
            if (drain == 40) begin drain = 0; if (used > 0) used = used - 1; end
        end
    end
    assign idle = !busy && !con_busy;
endmodule
