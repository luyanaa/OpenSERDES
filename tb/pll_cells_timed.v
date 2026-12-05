`timescale 1ns/1fs
`default_nettype none
`ifndef PMA_RATE_MHZ
`define PMA_RATE_MHZ 500
`endif

// Digital timing stand-ins, not analog tuning/loading/PVT proof.
// 22 INV + a two-INV NAND traversal gives T = 48*INV. All tap buffers
// retain their delays, including the lower/upper one-inverter asymmetry.
module PLL_CELL_INVX4 (
`ifdef WITH_POWER
    inout wire VDD, VSS,
`endif
    input wire I, output wire ZN
);
    assign #(1000.0 / (48.0 * `PMA_RATE_MHZ)) ZN = ~I;
endmodule

module PLL_CELL_INVX1 (
`ifdef WITH_POWER
    inout wire VDD, VSS,
`endif
    input wire I, output wire ZN
);
    assign #(1000.0 / (48.0 * `PMA_RATE_MHZ)) ZN = ~I;
endmodule

module PLL_CELL_BUFFX0 (
`ifdef WITH_POWER
    inout wire VDD, VSS,
`endif
    input wire I, output wire Z
);
    assign #(1000.0 / (48.0 * `PMA_RATE_MHZ)) Z = I;
endmodule

module PLL_CELL_NAND2X1 (
`ifdef WITH_POWER
    inout wire VDD, VSS,
`endif
    input wire A0, A1, output wire ZN
);
    assign #(2000.0 / (48.0 * `PMA_RATE_MHZ)) ZN = ~(A0 & A1);
endmodule

module PLL_CELL_KICK_PU (
`ifdef WITH_POWER
    inout wire VDD, VSS,
`endif
    inout wire NODE, input wire KICKB
);
    // Start with EN low for chain fill. Weak pullup cannot fight a driven
    // NAND during release; this is not an analog power-up/X-resolution model.
    assign (weak1, highz0) NODE = KICKB ? 1'bz : 1'b1;
endmodule

// Load-only placeholders: no NODE driver and no modeled capacitance.
module PLL_CELL_COARSE_BIT #(
    parameter integer NFINGERS = 1,
    parameter integer SW_M = 1
) (
`ifdef WITH_POWER
    inout wire VDD, VSS,
`endif
    inout wire NODE, input wire EN
);
endmodule

module PLL_CELL_FINE_UNIT #(
    parameter integer NFINGERS = 1,
    parameter integer SW_M = 1
) (
`ifdef WITH_POWER
    inout wire VDD, VSS,
`endif
    inout wire NODE, input wire EN
);
endmodule

module PLL_CELL_DECAP4 (
`ifdef WITH_POWER
    inout wire VDD, VSS
`endif
);
endmodule
`default_nettype wire
