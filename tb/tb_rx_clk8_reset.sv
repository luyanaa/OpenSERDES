`timescale 1ns/1fs
`default_nettype none
`ifndef PMA_RATE_MHZ
`define PMA_RATE_MHZ 500
`endif

module tb_rx_clk8_reset;
    localparam real T = 1000.0 / `PMA_RATE_MHZ;
    logic rst_n = 0, dco_en = 0;
    wire clk_q, dco;
    wire [7:0] phases;
    wire [2:0] pi_code;
    wire [7:0] pi_frac;
    wire signed [12:0] freq_trim;
    integer raw_edges = 0, q_edges = 0, total_q = 0;
    integer phase_edges [0:7];

    cdr_decimated_loop #(.LOCK_EDGES(3)) u_loop (
        .clk_q(clk_q), .rst_n(rst_n), .enable(1'b1),
        .vote(4'sd4), .vote_valid(1'b1), .phase_init(3'd0),
        .pi_code(pi_code), .pi_frac(pi_frac), .freq_trim(freq_trim),
        .lock(), .lock_stale(), .slip_evt(), .slip_pi(),
        .slip_drop(), .slip_insert()
    );
    rx_clk8 #(.PERIOD_NS(T), .PH_OFF_NS(T * 0.09375)) u_clk (
        .DCO_EN(dco_en), .rst_n(rst_n), .pi_code(pi_code), .pi_frac(pi_frac),
        .clk_q(clk_q), .clk_ph(phases), .dco_out(dco), .dco_out_n()
    );

    always @(posedge dco) if (dco_en) raw_edges++;
    always @(negedge rst_n) begin
        q_edges = 0;
        for (integer p = 0; p < 8; p++) phase_edges[p] = 0;
    end
    always @(posedge clk_q) begin
        if (!rst_n || !dco_en) $fatal(1, "RX_RESET_CLOCK: group edge while held off");
        q_edges++;
        total_q++;
    end
    for (genvar p = 0; p < 8; p++) begin : g_monitor
        always @(posedge phases[p]) begin
            if (!rst_n || !dco_en) $fatal(1, "RX_RESET_CLOCK: sampler edge while held off");
            phase_edges[p]++;
        end
    end

    task automatic check_groups;
        for (integer p = 0; p < 8; p++)
            if (phase_edges[p] < q_edges - 1 || phase_edges[p] > q_edges)
                $fatal(1, "RX_RESET_PHASE: phase=%0d edges=%0d groups=%0d", p, phase_edges[p], q_edges);
    endtask

    task automatic reset_pi;
        rst_n = 0;
        #0.000002;
        if ({clk_q, phases} !== 9'b0 || {pi_code, pi_frac} !== 11'b0 || freq_trim !== 13'sd0)
            $fatal(1, "RX_RESET_STATE: asynchronous PI/CDR reset failed");
    endtask

    initial begin
        integer before_raw;
        rst_n = 1;
        #0.000001;
        reset_pi;
        #(3*T);
        dco_en = 1;
        repeat (3) @(negedge dco);
        rst_n = 1;
        wait ({pi_code, pi_frac} >= 135);
        @(negedge clk_q);
        check_groups;
        #(0.05*T);
        reset_pi;
        before_raw = raw_edges;
        #(3*T);
        if (raw_edges < before_raw + 2) $fatal(1, "RX_RESET_RING: PI reset stopped the DCO");
        rst_n = 1;
        repeat (128) @(negedge clk_q);
        check_groups;

        reset_pi;
        dco_en = 0;
        #(T/10.0);
        dco_en = 1;
        repeat (3) @(negedge dco);
        rst_n = 1;
        repeat (128) @(negedge clk_q);
        check_groups;

        reset_pi;
        dco_en = 0;
        #(3*T);
        if ({clk_q, phases} !== 9'b0) $fatal(1, "RX_RESET_GATED: pending edge survived stop");
        dco_en = 1;
        repeat (3) @(negedge dco);
        rst_n = 1;
        repeat (32) @(negedge clk_q);
        check_groups;
        if (total_q < 300) $fatal(1, "RX_RESET_COVERAGE");
        $display("PASS: tb_rx_clk8_reset rate=%0dMHz groups=%0d raw_edges=%0d", `PMA_RATE_MHZ, total_q, raw_edges);
        $finish;
    end

    initial begin
        #(2000*T);
        $fatal(1, "RX_RESET_WATCHDOG");
    end
endmodule
`default_nettype wire
