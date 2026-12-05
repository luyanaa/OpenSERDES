`timescale 1ns/1ps
`default_nettype none
/* verilator lint_off DECLFILENAME */
// File name kept as-is; the module inside is the PRBS31 word generator cell.

// Standalone quarter-rate PRBS31 TX: word generator -> phase mux -> driver.
// Four successive MSBs of x^31+x^28+1 leave LSB-first in each nibble.
// clk_word must load a word between ph3 and the following ph0; the caller
// supplies it even with internal phase clocks. At 500 MHz, nominal phase
// spacing is 500 ps and the word clock leads ph0 by 250 ps.
// data_valid marks the loaded word; disable holds the source state/valid,
// clear reseeds it, and reset also clears the serializer. Asynchronous DCO
// stop/restart is not a glitchless stream pause: hold reset across it.

// Parallel PRBS31 front: 4 bits per word clock, LSB-first (nibble[0] first).
module prbs31_word_gen #(
    parameter logic [30:0] SEED = 31'h7FFF_FFFF
) (
    input  wire        clk_word,
    input  wire        rst_n,
    input  wire        enable,
    input  wire        clear,
    output logic [3:0] nibble,
    output logic       valid
);
    logic [30:0] state_q;

    // Advance the LFSR four steps (combinational shift of the same feedback
    // polynomial prbs_gen uses: state_q[30] ^ state_q[27]).
    function [30:0] adv4;
        input [30:0] s;
        integer i;
        reg [30:0] t;
        begin
            t = s;
            for (i = 0; i < 4; i = i + 1)
                t = {t[29:0], t[30] ^ t[27]};
            adv4 = t;
        end
    endfunction

    // The four bits serialized next, LSB-first: nibble[0] leaves first on
    // ph0.  First out is the current MSB (prbs_gen convention), then the MSBs
    // of the 1-, 2- and 3-step-advanced states (= state_q[29], [28], [27]).
    assign nibble = {state_q[27], state_q[28], state_q[29], state_q[30]};

    always_ff @(posedge clk_word or negedge rst_n) begin
        if (!rst_n) begin
            state_q <= SEED;
            valid   <= 1'b0;
        end else if (clear) begin
            state_q <= SEED;
            valid   <= 1'b0;
        end else if (enable) begin
            state_q <= adv4(state_q);
            valid   <= 1'b1;
        end
    end

endmodule

// USE_REAL_CLOCK selects tx_clk4 and its pinned DCO instead of external
// phases. dco_en gates either internal clock model; external clocks remain
// the caller's responsibility. TX_PERIOD_NS applies only to behavioral sim.
module tx_prbs31_macro #(
    parameter logic [30:0] PRBS_SEED    = 31'h7FFF_FFFF,
    parameter bit          USE_REAL_CLOCK = 1'b0, // 1: internal tx_clk4/PLL_MULTIPHASE_DCO
    parameter integer      TX_STEP        = 6,
    parameter integer      TX_CLOSE_LOAD  = 1,
    parameter real         TX_PERIOD_NS   = 2.0
) (
    input  wire        clk_word,      // 500 MHz word clock (digital loop)
    input  wire [3:0]  clk_ph,        // ideal 500 MHz phases, 90 deg apart
                                       // (unused when USE_REAL_CLOCK=1)
    input  wire        rst_n,
    input  wire        enable,        // 0: LFSR holds, stream repeats last bits
    input  wire        clear,         // reseed the LFSR
    input  wire        dco_en,        // ring enable (USE_REAL_CLOCK=1 only)
    output logic       serial_out,    // 2 Gb/s serial stream
    output logic       data_valid,
    output logic [3:0] nibble_dbg
);
    logic [3:0] nib;
    logic       dv;
    logic       ser_mux;

    // Serializer phase clocks: external ideal set, or the real DCO phases.
    // ph_ser is the observation point for the TB (hierarchical ref).
    wire [3:0] ph_ser;
    generate
        if (USE_REAL_CLOCK) begin : g_real_clk
            tx_clk4 #(
                .STEP        (TX_STEP),
                .CLOSE_LOAD  (TX_CLOSE_LOAD),
                .PERIOD_NS   (TX_PERIOD_NS),
                .PH0_T_NS    (TX_PERIOD_NS / 4.0)
            ) u_clk4 (
                .DCO_EN   (dco_en),
                .clk_ph   (ph_ser),
                .dco_out  (),
                .dco_out_n()
            );
        end else begin : g_ext_clk
            assign ph_ser = clk_ph;
        end
    endgenerate

    prbs31_word_gen #(.SEED(PRBS_SEED)) u_prbs (
        .clk_word (clk_word),
        .rst_n    (rst_n),
        .enable   (enable),
        .clear    (clear),
        .nibble   (nib),
        .valid    (dv)
    );

    tx_parallel_mux #(
        .LSB_FIRST    (1'b1),
        .RETIME_INPUT (1'b1)
    ) u_mux (
        .clk_word  (clk_word),
        .clk_ph    (ph_ser),
        .rst_n     (rst_n),
        .enable    (1'b1),
        .nibble_in (nib),
        .serial_out(ser_mux)
    );

    tx_driver u_driver (
        .IN (ser_mux),
        .OUT(serial_out)
    );

    assign data_valid = dv;
    assign nibble_dbg = nib;

endmodule

`default_nettype wire
