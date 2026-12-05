`timescale 1ns/1fs
`default_nettype none

// Controllable reference isolates PI scheduling from the separate timed-cell ring regression.
module PLL_MULTIPHASE_DCO #(
    parameter PH_W = 3, DELAY_BITS = 0, STEP = 6, CLOSE_LOAD = 1, NSTAGE_ADJ = 2
) (
    input wire DCO_EN,
    output reg DCO_OUT = 0,
    output wire DCO_OUT_N,
    output wire [(1<<PH_W)-1:0] PHASE,
    input wire [4:0] COARSE,
    input wire signed [5:0] FINE,
    output wire [2*((1<<PH_W)*STEP/2-NSTAGE_ADJ)-1:0] ANCHOR
);
    real half_period = 1.0;
    bit running = 1;
    always begin
        #(half_period);
        DCO_OUT = DCO_EN && running ? ~DCO_OUT : 1'b0;
    end
    assign DCO_OUT_N = ~DCO_OUT;
    assign PHASE = '0;
    assign ANCHOR = '0;
    initial begin
        #0.001;
        if (COARSE !== 5'd0 || FINE !== 6'sd0 || STEP != 6 || NSTAGE_ADJ != 2)
            $fatal(1, "RX DCO interface mismatch");
    end
endmodule

module tb_rx_clk8_causal;
    localparam real PERIOD = 2.0;
    localparam real LATENCY = 1.25 * PERIOD;
    logic en = 0;
    logic [10:0] code = 0;
    wire clk_q, dco;
    wire [7:0] phases;
    rx_clk8 dut (
        .DCO_EN(en), .rst_n(1'b1), .pi_code(code[10:8]), .pi_frac(code[7:0]),
        .clk_q(clk_q), .clk_ph(phases), .dco_out(dco), .dco_out_n()
    );

    real reference_times [0:16383];
    int reference_count = 0;
    reg previous_dco = 0;
    bit checking = 0;
    int walk_step = 0, wraps = 0;
    int q_rises = 0, all_rises = 0, edge_checks = 0;
    int phase_rises [0:7];
    longint expected_q = 0, expected_q_fall = 0;
    longint expected_rise [0:7], expected_fall [0:7];
    bit q_fall_valid = 0;
    bit rise_valid [0:7], fall_valid [0:7];

    always @(dco) begin
        if (en && dco === 1'b1 && previous_dco === 1'b0) begin
            if (reference_count >= 16384) $fatal(1, "Clock oracle overflow");
            reference_times[reference_count] = $realtime;
            reference_count++;
        end
        previous_dco = dco;
    end

    task automatic check_time(input longint tick, input int clock_id);
        longint interval;
        real expected_time, error_ns;
        begin
            interval = tick / 2048;
            if (interval + 1 >= reference_count)
                $fatal(1, "Clock edge lacks measured reference interval");
            expected_time = reference_times[interval] + LATENCY +
                (tick % 2048) / 2048.0 *
                (reference_times[interval+1] - reference_times[interval]);
            error_ns = $realtime - expected_time;
            if (error_ns < -0.000002 || error_ns > 0.000002)
                $fatal(1, "Clock interpolation mismatch clock=%0d tick=%0d error=%0.9f ns",
                       clock_id, tick, error_ns);
            edge_checks++;
        end
    endtask

    task automatic check_horizon;
        if (!en || reference_count < 2)
            $fatal(1, "Clock rise without an enabled, measured reference");
        if ($realtime >= reference_times[reference_count-1] + LATENCY)
            $fatal(1, "Clock rise after the certified reference horizon");
    endtask

    always @(posedge clk_q) begin
        check_horizon;
        all_rises++;
        if (checking) begin
            check_time(expected_q, 0);
            q_rises++;
            expected_q_fall = expected_q + 1024;
            q_fall_valid = 1;
            for (int k = 0; k < 8; k++) begin
                if (rise_valid[k]) $fatal(1, "Missing sampler phase %0d", k);
                expected_rise[k] = expected_q + 192 + k*256;
                rise_valid[k] = 1;
            end
            if (int'(code) + walk_step > 2047 || int'(code) + walk_step < 0) wraps++;
            code <= 11'(int'(code) + walk_step);
            expected_q += 2048 + walk_step;
        end
    end

    always @(negedge clk_q) begin
        if (checking && q_fall_valid) begin
            check_time(expected_q_fall, 1);
            q_fall_valid = 0;
        end
    end

    for (genvar k = 0; k < 8; k++) begin : g_check_phase
        always @(posedge phases[k]) begin
            check_horizon;
            all_rises++;
            if (checking) begin
                if (!rise_valid[k]) $fatal(1, "Unexpected sampler phase %0d", k);
                check_time(expected_rise[k], 2+2*k);
                rise_valid[k] = 0;
                phase_rises[k]++;
                expected_fall[k] = expected_rise[k] + 256;
                fall_valid[k] = 1;
            end
        end
        always @(negedge phases[k]) begin
            if (checking && fall_valid[k]) begin
                check_time(expected_fall[k], 3+2*k);
                fall_valid[k] = 0;
            end
        end
    end

    task automatic start_epoch(input int initial_code, input bit toggle_enable = 1);
        begin
            checking = 0;
            if (toggle_enable) begin
                en = 0;
                #(2*PERIOD);
            end
            if ({clk_q, phases} !== 9'b0) $fatal(1, "Clock not held off");
            reference_count = 0;
            previous_dco = dco;
            code = 11'(initial_code);
            expected_q = initial_code;
            walk_step = 0;
            q_rises = 0;
            q_fall_valid = 0;
            for (int k = 0; k < 8; k++) begin
                phase_rises[k] = 0;
                rise_valid[k] = 0;
                fall_valid[k] = 0;
            end
            dut.u_dco.running = 1;
            checking = 1;
            en = 1;
        end
    endtask

    task automatic check_phase_counts;
        begin
            for (int k = 0; k < 8; k++)
                if (phase_rises[k] < q_rises-1 || phase_rises[k] > q_rises)
                    $fatal(1, "Sampler phase %0d missed groups: %0d/%0d", k, phase_rises[k], q_rises);
        end
    endtask

    initial begin : scenarios
        int stopped_count, before_wraps;
        start_epoch(0);
        repeat (32) @(negedge clk_q);
        check_phase_counts;
        walk_step = 24;
        before_wraps = wraps;
        repeat (1024) @(negedge clk_q);
        if (wraps - before_wraps < 8) $fatal(1, "Insufficient positive wrap coverage");
        walk_step = -24;
        before_wraps = wraps;
        repeat (1024) @(negedge clk_q);
        if (wraps - before_wraps < 8) $fatal(1, "Insufficient negative wrap coverage");
        walk_step = 0;
        check_phase_counts;

        @(negedge dco);
        dut.u_dco.half_period = 1.10;
        repeat (64) @(negedge clk_q);
        for (int i = 0; i < 128; i++) begin
            @(negedge dco);
            dut.u_dco.half_period = (i % 2 == 0) ? 0.99 : 1.01;
        end
        repeat (16) @(negedge clk_q);
        check_phase_counts;

        checking = 0;
        dut.u_dco.running = 0;
        if ($test$plusargs("INJECT_LATE_EDGE")) begin
            #(reference_times[reference_count-1] + LATENCY + 0.01 - $realtime);
            force dut.clk_ph[0] = 1'b1;
            #0.001;
            force dut.clk_ph[0] = 1'b0;
            #0.000001;
            release dut.clk_ph[0];
        end
        #(LATENCY + 0.000002);
        stopped_count = all_rises;
        if ({clk_q, phases} !== 9'b0) $fatal(1, "Silent-stop tail did not drain");
        #(4*PERIOD);
        if (all_rises != stopped_count) $fatal(1, "RX clocks continued after silent DCO stop");

        start_epoch(1021, 0);
        walk_step = -16;
        repeat (64) @(negedge clk_q);
        check_phase_counts;

        dut.u_dco.half_period = 0.9;
        start_epoch(2040);
        walk_step = 8;
        repeat (64) @(negedge clk_q);
        check_phase_counts;
        checking = 0;
        #0.017;
        en = 0;
        #0.000002;
        stopped_count = all_rises;
        if ({clk_q, phases} !== 9'b0) $fatal(1, "Disable did not clear clocks");
        #(4*PERIOD);
        if (all_rises != stopped_count) $fatal(1, "Stale scheduled edge after disable");

        dut.u_dco.half_period = 1.0;
        start_epoch(7);
        repeat (32) @(negedge clk_q);
        check_phase_counts;

        checking = 0;
        en = 0;
        #0.000002;
        if ({clk_q, phases} !== 9'b0) $fatal(1, "Short disable did not clear clocks");
        stopped_count = all_rises;
        en = 1;
        @(posedge dco);
        #0.017;
        en = 0;
        #0.017;
        if (all_rises != stopped_count) $fatal(1, "Aborted restart generated clock edges");
        start_epoch(2039, 0);
        walk_step = -8;
        repeat (32) @(negedge clk_q);
        check_phase_counts;
        if (edge_checks < 30000) $fatal(1, "Insufficient clock edge coverage");
        $display("PASS: tb_rx_clk8_causal edges=%0d wraps=%0d", edge_checks, wraps);
        $finish;
    end

    initial begin
        #20000;
        $fatal(1, "RX causal clock watchdog timeout");
    end
endmodule
`default_nettype wire
