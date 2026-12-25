// sys_tb.sv - engine + printer + a model of the JTAG UART, for Verilator.
// Prints exactly what juart-terminal would show.
`default_nettype none
module sys_tb (input wire clk, input wire rst, input wire start, input wire [8:0] psel, output wire idle);
    logic tok_valid, tok_after_bos, tok_prompt, done, busy, pr_busy;
    logic [8:0] tok_id, ntok;
    logic [31:0] ncycles;
    llm_engine #(.MEM("mem/")) u_engine (.clk(clk), .rst(rst), .start(start), .prompt_sel(psel), .steps(9'd256),
        .busy(busy), .tok_valid(tok_valid), .tok_id(tok_id), .tok_after_bos(tok_after_bos), .tok_prompt(tok_prompt), .done(done),
        .ntok(ntok), .ncycles(ncycles));
    logic cs, addr, rd_n, wr_n;
    logic [31:0] wdata, rdata;
    logic wait_r;
    printer #(.MEM("mem/")) u_printer (.clk(clk), .rst(rst), .tok_valid(tok_valid), .tok_id(tok_id),
        .tok_after_bos(tok_after_bos), .tok_prompt(tok_prompt), .story_done(done), .ntok(ntok), .ncycles(ncycles), .busy(pr_busy),
        .av_chipselect(cs), .av_address(addr), .av_read_n(rd_n), .av_write_n(wr_n), .av_writedata(wdata),
        .av_readdata(rdata), .av_waitrequest(wait_r));
    // UART model: same handshake as altera_avalon_jtag_uart, 64-byte FIFO drained every 40 clocks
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
    assign idle = !busy && !pr_busy;
endmodule
