`timescale 1ns/1fs
`default_nettype none
`ifndef PMA_RATE_MHZ
`define PMA_RATE_MHZ 500
`endif

module tb_rx_parallel_pma #(
    parameter int RATE_MHZ = `PMA_RATE_MHZ,
    parameter int N_CHECK = 4000,
    parameter real PPM_DEF = 0.0,
    parameter int PAT_DEF = 0,
    parameter int PH_OFF_DEF = 0,
    parameter int LOCK_BUDGET = 40000,
    parameter int MIN_WRAPS = 0
);
    localparam int DATA_W = 16;
    localparam int N_TX = N_CHECK + 16384;
    localparam int N_RX = N_CHECK + 2048;
    localparam real UI_NS = 250.0 / RATE_MHZ;
    localparam real PERIOD_NS = 4.0 * UI_NS;
    localparam real PH_OFF_NS = 0.375 * UI_NS;

    logic rst_n = 0, enable = 0, dco_en = 0, data_in = 0;
    wire clk_q, dco_out;
    wire [7:0] clk_ph;
    wire [DATA_W-1:0] rx_word;
    wire word_valid, lock, lock_stale, slip_evt;
    wire [1:0] slip_drop, slip_insert;
    wire [2:0] pi_code;
    wire [7:0] pi_frac;
    wire signed [12:0] freq_trim;

    cdr_parallel_top #(
        .PH_W(3), .FREQ_FRAC(8), .DECIM(16), .KI(1), .KP_SHIFT(5),
        .LEAK_UI_BITS(12), .LOCK_EDGES(128), .LOCK_STALE_BITS(16),
        .FRAC_BITS(12), .DATA_W(DATA_W), .ROT_EN(0), .CLK_FOLLOW(1)
    ) dut (
        .clk_q(clk_q), .clk_ph(clk_ph), .rst_n(rst_n), .enable(enable),
        .data_in(data_in), .phase_init(3'd0), .rx_word(rx_word),
        .word_valid(word_valid), .lock(lock), .lock_stale(lock_stale),
        .slip_evt(slip_evt), .slip_drop(slip_drop), .slip_insert(slip_insert),
        .pi_code(pi_code), .pi_frac(pi_frac), .freq_trim(freq_trim)
    );

    rx_clk8 #(.PERIOD_NS(PERIOD_NS), .PH_OFF_NS(PH_OFF_NS)) u_clk8 (
        .DCO_EN(dco_en), .rst_n(rst_n), .pi_code(pi_code), .pi_frac(pi_frac),
        .clk_q(clk_q), .clk_ph(clk_ph), .dco_out(dco_out), .dco_out_n()
    );

    real ppm, bit_period, t0;
    int pattern, ph_off;
    logic tx_bits [0:N_TX-1];
    logic rx_bits [0:N_RX-1];
    int rxcnt = 0, nsteps = 0, wraps = 0;
    int last_code = 0, phase_walk = 0;
    int sampler_checks = 0, pipeline_checks = 0;
    logic [7:0] expected_samples = 0;
    logic [3:0] group_history [0:2];
    int history_count = 0;
    int ring_edges = 0;
    real ring_last = 0.0, ring_period = 0.0;

    initial begin
        logic [30:0] state;
        logic prb, burst_tail;
        int ignored;
        ppm = PPM_DEF;
        pattern = PAT_DEF;
        ph_off = PH_OFF_DEF;
        ignored = $value$plusargs("PPM=%f", ppm);
        ignored = $value$plusargs("PATTERN=%d", pattern);
        ignored = $value$plusargs("PH_OFF=%d", ph_off);
        if (N_CHECK < 128 || pattern < 0 || pattern > 3)
            $fatal(1, "Invalid RX test configuration");
        bit_period = UI_NS * (1.0 + ppm / 1000000.0);
        t0 = 5.0 * PERIOD_NS + 0.25 * UI_NS * ph_off + 0.04 * UI_NS;
        state = 31'h7fffffff;
        burst_tail = 0;
        for (int i = 0; i < N_TX; i++) begin
            prb = state[30];
            state = {state[29:0], state[30] ^ state[27]};
            case (pattern)
                0: tx_bits[i] = prb;
                1: tx_bits[i] = (i % 2 == 0);
                2: begin
                    if (i % 128 < 32) burst_tail = prb;
                    tx_bits[i] = (i % 128 < 32) ? prb : burst_tail;
                end
                3: tx_bits[i] = prb && (i % 16 < 2);
            endcase
        end
        #(t0);
        for (int i = 0; i < N_TX; i++) begin
            data_in = tx_bits[i];
            #(bit_period);
        end
    end

    for (genvar g = 0; g < 8; g++) begin : g_sampler_check
        logic expected_bit;
        always @(posedge clk_ph[g]) begin
            expected_bit = data_in;
            expected_samples[g] = expected_bit;
            if (rst_n) begin
                #0.000001;
                sampler_checks++;
                if (dut.u_bank.g_smp[g].u_smp.q !== expected_bit)
                    $fatal(1, "RX sampler mismatch phase=%0d", g);
            end
        end
    end

    always @(posedge clk_q) begin : pipeline_monitor
        logic [3:0] completed_group;
        completed_group = {expected_samples[6], expected_samples[4],
                           expected_samples[2], expected_samples[0]};
        #0.000001;
        if (!rst_n) begin
            history_count = 0;
        end else begin
            if (history_count >= 3) begin
                pipeline_checks++;
                if (dut.eff_data !== group_history[2])
                    $fatal(1, "RX sample pipeline mismatch");
            end
            group_history[2] = group_history[1];
            group_history[1] = group_history[0];
            group_history[0] = completed_group;
            history_count++;
        end
    end

    always @(posedge dco_out) begin
        if (dco_en && dco_out === 1'b1) begin
            if (ring_edges > 0) ring_period = $realtime - ring_last;
            ring_last = $realtime;
            ring_edges++;
        end
    end

    always @(posedge clk_q) begin : phase_monitor
        int code, delta;
        #0.000002;
        code = {pi_code, pi_frac};
        if (enable) begin
            delta = code - last_code;
            if (delta > 1024) delta -= 2048;
            if (delta < -1024) delta += 2048;
            phase_walk += delta;
            wraps = ((phase_walk < 0) ? -phase_walk : phase_walk) / 2048;
            if (slip_evt) nsteps++;
        end
        last_code = code;
    end

    initial begin
        rst_n = 1;
        #0.000001;
        rst_n = 0;
        if (!$test$plusargs("FORCE_TIMEOUT")) begin
            #(0.75 * PERIOD_NS);
            dco_en = 1;
            repeat (3) @(negedge dco_out);
            rst_n = 1;
            repeat (2) @(negedge clk_q);
            enable = 1;
        end
    end

    initial begin : check_stream
        int lock_wait, best_cand, candidate, mismatches, errors;
        wait (enable);
        lock_wait = 0;
        while (lock !== 1'b1 && lock_wait < LOCK_BUDGET) begin
            @(posedge clk_q);
            #0.000003;
            lock_wait++;
        end
        if (lock !== 1'b1) $fatal(1, "RX lock timeout");
        while (rxcnt < N_RX) begin
            @(posedge clk_q);
            #0.000003;
            if (lock !== 1'b1 || lock_stale !== 1'b0)
                $fatal(1, "RX lost lock during continuous check");
            if (word_valid === 1'b1) begin
                for (int i = 0; i < DATA_W && rxcnt < N_RX; i++) begin
                    rx_bits[rxcnt] = rx_word[i];
                    rxcnt++;
                end
            end else if (word_valid !== 1'b0) begin
                $fatal(1, "RX unknown word_valid");
            end
        end

        // Freeze one alignment; subsequent errors must never trigger re-alignment.
        best_cand = -1;
        candidate = 0;
        while (candidate + N_CHECK <= N_TX && best_cand < 0) begin
            mismatches = 0;
            for (int i = 0; i < 128; i++)
                if (rx_bits[i] !== tx_bits[candidate + i]) mismatches++;
            if (mismatches == 0) best_cand = candidate;
            candidate++;
        end
        if (best_cand < 0) $fatal(1, "RX alignment failed");
        if ($test$plusargs("INJECT_ERROR")) rx_bits[N_CHECK/2] = ~rx_bits[N_CHECK/2];
        if ($test$plusargs("INJECT_X")) rx_bits[N_CHECK/2] = 1'bx;
        errors = 0;
        for (int i = 0; i < N_CHECK; i++) begin
            if (rx_bits[i] !== tx_bits[best_cand + i]) begin
                if (errors < 8)
                    $display("RX mismatch bit=%0d got=%b expected=%b", i,
                             rx_bits[i], tx_bits[best_cand+i]);
                errors++;
            end
        end
        if (errors != 0) $fatal(1, "RX stream mismatch: %0d errors", errors);
        if (sampler_checks == 0 || pipeline_checks == 0 || wraps < MIN_WRAPS)
            $fatal(1, "RX insufficient coverage: sampler=%0d pipeline=%0d wraps=%0d",
                   sampler_checks, pipeline_checks, wraps);
`ifndef RX_CLK8_BEHAVIORAL
        if (ring_edges < 32 || ring_period < PERIOD_NS * 0.998 ||
            ring_period > PERIOD_NS * 1.002)
            $fatal(1, "RX DCO period/count invalid: %0.6f ns, %0d edges", ring_period, ring_edges);
`endif
        $display("PASS: tb_rx_parallel_pma rate=%0d ppm=%0.0f pattern=%0d phase=%0d bits=%0d errors=0 wraps=%0d steps=%0d lock_cycles=%0d",
                 RATE_MHZ, ppm, pattern, ph_off, N_CHECK, wraps, nsteps, lock_wait);
        $finish;
    end

    initial begin
        #(($test$plusargs("FORCE_TIMEOUT") ? 20.0 : 2000000.0) * 500.0 / RATE_MHZ);
        $fatal(1, "RX watchdog timeout");
    end
endmodule
`default_nettype wire
