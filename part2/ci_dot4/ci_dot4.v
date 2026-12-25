// Nios V custom instruction: 4-way signed int8 dot product.
//   result = sum over bytes k of int8(data0[k]) * int8(data1[k])
// Handshake (from the Nios V/g 26.3 core RTL): the core holds `enable` high
// while the instruction waits in its M1 stage, and needs `done` to arrive at
// least one clock later; a same-cycle (combinational) done leaves the core's
// ci_pending flag set and the CPU hangs. So both done and result are registered.
module ci_dot4 (
    input  wire        clk,
    input  wire        reset,
    input  wire        enable,
    input  wire [31:0] ctrl,
    input  wire [31:0] data0,
    input  wire [31:0] data1,
    input  wire [31:0] alu_result,
    output reg  [31:0] result,
    output reg         done
);
    wire signed [15:0] p0 = $signed(data0[ 7: 0]) * $signed(data1[ 7: 0]);
    wire signed [15:0] p1 = $signed(data0[15: 8]) * $signed(data1[15: 8]);
    wire signed [15:0] p2 = $signed(data0[23:16]) * $signed(data1[23:16]);
    wire signed [15:0] p3 = $signed(data0[31:24]) * $signed(data1[31:24]);
    always @(posedge clk or posedge reset) begin
        if (reset) begin
            done   <= 1'b0;
            result <= 32'd0;
        end else begin
            done   <= enable;
            result <= p0 + p1 + p2 + p3;
        end
    end
endmodule
