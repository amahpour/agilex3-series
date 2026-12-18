// Part 1, design 2: a 4-bit counter on the LEDs, steered by the switches.
// Board: Terasic Atum A3 Nano (Altera Agilex 3, A3CZ135BB18AE7S)
//
//   SW[0]  direction: 0 = count up,     1 = count down
//   SW[1]  speed:     0 = 2 steps/s,    1 = 8 steps/s
//   KEY[0] hold to reset the count to 0
//   KEY[1] hold to pause
//
// KEY reads 0 while pressed. LEDs are active-low (0 = on).
module switch_counter #(
    parameter integer CLK_HZ = 50_000_000
) (
    input        CLOCK0_50,
    input  [1:0] KEY,
    input  [1:0] SW,
    output [3:0] LED
);
    localparam integer SLOW_DIV = CLK_HZ / 2;   // 2 steps per second
    localparam integer FAST_DIV = CLK_HZ / 8;   // 8 steps per second

    wire ninit_done;
    reset_release u_reset_release (.ninit_done(ninit_done));

    // The switches and buttons are not in step with our clock. Pass each
    // through two flip-flops before using it (a "synchronizer").
    reg [3:0] sync1 = 4'b0011, sync2 = 4'b0011;
    always @(posedge CLOCK0_50) begin
        sync1 <= {SW, KEY};
        sync2 <= sync1;
    end
    wire key_reset = ~sync2[0];   // KEY[0] pressed
    wire key_pause = ~sync2[1];   // KEY[1] pressed
    wire sw_down   =  sync2[2];   // SW[0] = 1 -> count down
    wire sw_fast   =  sync2[3];   // SW[1] = 1 -> fast

    // Tick generator: one-clock pulse every 1/2 s or 1/8 s.
    reg [31:0] div  = 0;
    reg        tick = 0;
    always @(posedge CLOCK0_50) begin
        tick <= 1'b0;
        if (ninit_done) begin
            div <= 0;
        end else if (div >= (sw_fast ? FAST_DIV : SLOW_DIV) - 1) begin
            div  <= 0;
            tick <= 1'b1;
        end else begin
            div <= div + 1;
        end
    end

    // The counter itself.
    reg [3:0] count = 0;
    always @(posedge CLOCK0_50) begin
        if (ninit_done || key_reset)
            count <= 0;
        else if (tick && !key_pause)
            count <= sw_down ? count - 1 : count + 1;
    end

    assign LED = ~count;   // active-low
endmodule
