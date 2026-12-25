// Part 2: a Nios V/g system on the Atum A3 Nano.
// The CPU runs at 100 MHz, the SDRAM at 75 MHz (the same clock plan as Altera's example, see ip/make_ip.sh).
module top (
    input  wire        CLOCK0_50,
    input  wire [1:0]  KEY,          // active-low push buttons
    input  wire [1:0]  SW,           // slide switches
    output wire [3:0]  LED,          // active-low LEDs
    output wire        DRAM_CLK,
    output wire        DRAM_CKE,
    output wire [12:0] DRAM_ADDR,
    output wire [1:0]  DRAM_BA,
    inout  wire [31:0] DRAM_DQ,
    output wire        DRAM_CS_n,
    output wire        DRAM_WE_n,
    output wire        DRAM_CAS_n,
    output wire        DRAM_RAS_n,
    output wire [3:0]  DRAM_DQM
);
    wire ninit_done;                 // 1 until the whole chip is configured
    reset_release u_rr (.ninit_done(ninit_done));

    wire cpu_clk, sdram_clk, pll_locked;
    sys_pll u_pll (
        .rst      (ninit_done),
        .refclk   (CLOCK0_50),
        .locked   (pll_locked),
        .outclk_0 (cpu_clk),         // 100 MHz
        .outclk_1 (DRAM_CLK),        // 75 MHz, -70 degrees, to the SDRAM pin
        .outclk_2 (sdram_clk)        // 75 MHz, controller clock
    );
    wire sys_reset = ~pll_locked;

    wire [31:0] dq_out;
    wire        dq_oe;
    assign DRAM_DQ = dq_oe ? dq_out : 32'hZZZZ_ZZZZ;

    wire [3:0] led_on;               // 1 = LED lit
    assign LED = ~led_on;

    niosv_sys u_sys (
        .cpu_clk_clk          (cpu_clk),
        .cpu_reset_reset      (sys_reset),
        .sdram_clk_clk        (sdram_clk),
        .sdram_reset_reset    (sys_reset),
        .led_export           (led_on),
        .sw_export            (SW),
        .key_export           (~KEY),        // 1 = pressed
        .sdram_cke            (DRAM_CKE),
        .sdram_cs_n           (DRAM_CS_n),
        .sdram_ras_n          (DRAM_RAS_n),
        .sdram_cas_n          (DRAM_CAS_n),
        .sdram_we_n           (DRAM_WE_n),
        .sdram_dqm            (DRAM_DQM),
        .sdram_addr           (DRAM_ADDR),
        .sdram_ba             (DRAM_BA),
        .sdram_data_out       (dq_out),
        .sdram_data_oe        (dq_oe),
        .sdram_data_in        (DRAM_DQ)
    );
endmodule
