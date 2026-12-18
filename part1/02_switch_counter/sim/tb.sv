// Self-checking testbench: run with  ./sim/run.sh
// Uses CLK_HZ=80 so "2 steps/s" = every 40 clocks and "8 steps/s" = every 10.
`timescale 1ns/1ns
module tb;
    reg clk = 0; always #5 clk = ~clk;
    reg [1:0] KEY = 2'b11, SW = 2'b00;
    wire [3:0] LED;
    switch_counter #(.CLK_HZ(80)) dut (.CLOCK0_50(clk), .KEY(KEY), .SW(SW), .LED(LED));
    wire [3:0] count = ~LED;
    integer errors = 0;
    task automatic expect_count(input [3:0] want, input string what);
        if (count !== want) begin errors++; $display("FAIL %s: count=%0d want=%0d", what, count, want); end
        else $display("ok   %s: count=%0d", what, count);
    endtask
    task automatic clocks(input integer n); repeat (n) @(posedge clk); endtask
    initial begin
        clocks(8);                         expect_count(0,  "held in reset after config");
        clocks(40*3);                      expect_count(3,  "slow, up: 3 steps in 120 clocks");
        SW[1] = 1; clocks(10*4);           expect_count(7,  "fast, up: 4 more steps in 40 clocks");
        SW[0] = 1; clocks(10*2);           expect_count(5,  "fast, down: 2 steps back");
        KEY[1] = 0; clocks(50);            expect_count(5,  "KEY1 held: paused");
        KEY[1] = 1; SW[0] = 1; clocks(10*6); expect_count(15, "down past zero wraps to 15");
        KEY[0] = 0; clocks(5);             expect_count(0,  "KEY0 held: reset");
        KEY[0] = 1;
        if (errors == 0) $display("PASS"); else $display("FAILED: %0d errors", errors);
        $finish;
    end
endmodule
