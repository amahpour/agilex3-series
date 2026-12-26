// top_tb.sv - the real board top (rtl/top.sv) with stand-ins for the Altera IP,
// so sim/buttons.sh can work the buttons in Verilator.
`default_nettype none
module reset_release (output wire ninit_done);
    assign ninit_done = 1'b0;                      // device finished configuring
endmodule
module pll (input wire refclk, input wire rst, output wire outclk_0, output wire locked);
    assign outclk_0 = refclk;                      // the testbench clocks at 100 MHz directly
    logic [3:0] n = 4'd0;
    always_ff @(posedge refclk) if (n != 4'hf) n <= n + 4'd1;
    assign locked = (n == 4'hf);
endmodule
import "DPI-C" function int host_connected();
import "DPI-C" function void uart_put(input int c);  // each byte the board sends, to the C++ side
import "DPI-C" function int host_key();              // the next key typed in juart-terminal, or -1
// Same handshake as altera_avalon_jtag_uart: 64-byte FIFO, drained only while juart-terminal is connected;
// reading the data register takes the next key (bit 15 says there was one)
module jtag_uart (input wire clk, input wire rst_n, input wire av_chipselect, input wire av_address,
                  input wire av_read_n, output logic [31:0] av_readdata, input wire av_write_n,
                  input wire [31:0] av_writedata, output logic av_waitrequest, output wire av_irq);
    assign av_irq = 1'b0;
    int used = 0, drain = 0;
    always_ff @(posedge clk) begin
        if (!rst_n) begin av_waitrequest <= 1'b1; used = 0; end
        else begin
            av_waitrequest <= ~(av_chipselect & (~av_read_n | ~av_write_n) & av_waitrequest);
            if (av_chipselect & ~av_write_n & av_waitrequest) begin
                if (used >= 64) $display("\nUART OVERFLOW");
                uart_put(int'(av_writedata[7:0]));
                used = used + 1;
            end
            if (av_chipselect & ~av_read_n & av_waitrequest) begin
                if (av_address) av_readdata <= {16'(64 - used), 16'd0};
                else begin
                    int k;
                    k = host_key();
                    av_readdata <= k >= 0 ? {16'd0, 1'b1, 7'd0, 8'(k)} : 32'd0;
                end
            end
            drain = drain + 1;
            if (drain == 40) begin drain = 0; if (used > 0 && host_connected() != 0) used = used - 1; end
        end
    end
endmodule
module top_tb (input wire clk, input wire [1:0] KEY, output wire [3:0] LED);
    top u_top (.CLOCK0_50(clk), .KEY(KEY), .LED(LED));
endmodule
