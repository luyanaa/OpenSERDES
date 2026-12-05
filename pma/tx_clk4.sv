`timescale 1ns/1fs
`default_nettype none

// Quarter-rate TX phases from the pinned multiphase DCO. STEP=6 with
// NSTAGE_ADJ=2 gives 22 inverters and an inverting NAND closure. Upper
// PHASE taps are complements, so select 0/2/4/6, not 0/4 plus inversions.
// Tap buffers add real skew; frequency and PVT require analog verification.
module tx_clk4 #(
    parameter integer STEP       = 6,
    parameter integer CLOSE_LOAD = 1,
    parameter real    PERIOD_NS  = 2.0,
    parameter real    PH0_T_NS   = 0.5  // behavioral delay from each enable
) (
    input  wire        DCO_EN,
    output logic [3:0] clk_ph,
    output wire        dco_out,
    output wire        dco_out_n
);

`ifdef TX_CLK4_BEHAVIORAL
    // Cancel all pending edges on disable; each restart gets a fresh epoch.
    for (genvar p = 0; p < 4; p++) begin : g_behavioral
        initial begin
            clk_ph[p] = 1'b0;
            forever begin
                wait (DCO_EN === 1'b1);
                fork
                    begin
                        #(PH0_T_NS + p * PERIOD_NS / 4.0);
                        forever begin
                            clk_ph[p] = 1'b1;
                            #(PERIOD_NS / 2.0);
                            clk_ph[p] = 1'b0;
                            #(PERIOD_NS / 2.0);
                        end
                    end
                    begin
                        wait (DCO_EN !== 1'b1);
                    end
                join_any
                disable fork;
                clk_ph[p] = 1'b0;
            end
        end
    end
    assign dco_out   = clk_ph[0];
    assign dco_out_n = ~clk_ph[0];
`else
    wire [7:0] PHASE;
    PLL_MULTIPHASE_DCO #(
        .PH_W      (3),
        .DELAY_BITS(0),
        .STEP      (STEP),
        .CLOSE_LOAD(CLOSE_LOAD),
        .NSTAGE_ADJ(2)
    ) u_dco (
        .DCO_EN   (DCO_EN),
        .DCO_OUT  (dco_out),
        .DCO_OUT_N(dco_out_n),
        .PHASE    (PHASE),
        .COARSE   (5'd0),
        .FINE     (6'sd0),
        .ANCHOR   ()
    );
    assign clk_ph = {PHASE[6], PHASE[4], PHASE[2], PHASE[0]};
`endif

endmodule
`default_nettype wire
