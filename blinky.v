// Hello world for the Terasic Atum A3 Nano (Agilex 3, A3CZ135BB18AE7S).
// LED[3:0] runs a binary counter at ~1.5 Hz on LED0. LEDs are active-low.
// Hold KEY[0] (active-low) to reset; SW[0] reverses the count direction.
module blinky (
    input        CLOCK0_50,
    input  [1:0] KEY,
    input  [1:0] SW,
    output [3:0] LED
);
    // Holds the design in reset until the FPGA has fully entered user mode
    // (required for Agilex 3: see the Reset Release IP in the Configuration User Guide).
    wire ninit_done;
    reset_release u_reset_release (.ninit_done(ninit_done));

    reg [27:0] cnt = 28'd0;
    always @(posedge CLOCK0_50)
        if (ninit_done || !KEY[0]) cnt <= 28'd0;
        else if (SW[0])  cnt <= cnt - 28'd1;
        else             cnt <= cnt + 28'd1;

    assign LED = ~cnt[27:24];
endmodule
