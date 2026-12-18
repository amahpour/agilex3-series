// Simulation stand-in for the Agilex 3 Reset Release IP: in reset for 4 clocks.
module reset_release (output ninit_done);
    reg [2:0] n = 0;
    reg       r = 1;
    always @(posedge tb.clk) if (n != 4) n <= n + 1; else r <= 0;
    assign ninit_done = r;
endmodule
