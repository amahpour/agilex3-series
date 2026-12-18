// Part 1, design 1: blink one LED once per second.
// Board: Terasic Atum A3 Nano (Altera Agilex 3, A3CZ135BB18AE7S)
//
// The 50 MHz clock ticks 50,000,000 times a second. We count 25,000,000
// ticks (half a second), flip the LED, and start counting again.
module blinky (
    input        CLOCK0_50,   // 50 MHz oscillator on the board
    output [3:0] LED          // four user LEDs, active-low (0 = on)
);
    // Agilex 3 needs this: it holds our logic in reset until the
    // FPGA has finished configuring and entered user mode.
    wire ninit_done;
    reset_release u_reset_release (.ninit_done(ninit_done));

    reg [24:0] count = 0;     // 25 bits is enough to count to 25 million
    reg        led   = 0;

    always @(posedge CLOCK0_50) begin
        if (ninit_done) begin
            count <= 0;
            led   <= 0;
        end else if (count == 25_000_000 - 1) begin
            count <= 0;
            led   <= ~led;    // half a second has passed: toggle
        end else begin
            count <= count + 1;
        end
    end

    // LEDs are active-low, so invert. LED[3:1] stay off.
    assign LED = {3'b111, ~led};
endmodule
