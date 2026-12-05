`timescale 1ns/1fs
`default_nettype none
`ifndef PMA_RATE_MHZ
`define PMA_RATE_MHZ 500
`endif

// Same clock, control, and independent bit scoreboard in both modes.
// Compile with -s tb_tx_prbs31_pma and optionally -DTX_CLK4_BEHAVIORAL.
// Structural builds use pma/adpll_gen/pll_multiphase_dco.v and
// tb/pll_cells_timed.v. +INJECT_ERROR / +FORCE_TIMEOUT must exit nonzero.
module tb_tx_prbs31_pma #(
    parameter integer NBITS = 20000
);
    localparam real T = 1000.0 / `PMA_RATE_MHZ;
    localparam real INV = T / 48.0;
    localparam real TIME_TOL = T / 1000.0;
    localparam real GAP_TOL = 1.2 * INV + TIME_TOL;
    localparam logic [30:0] SEED = 31'h7fff_ffff;
`ifdef TX_CLK4_BEHAVIORAL
    localparam MODE = "behavioral";
`else
    localparam MODE = "structural";
`endif

    logic rst_n, enable = 1'b0, clear = 1'b0, dco_en = 1'b0;
    wire serial, dv, clk_word;
    wire [3:0] nibble_dbg, ph_obs;
    tx_prbs31_macro #(
        .PRBS_SEED(SEED), .USE_REAL_CLOCK(1'b1), .TX_PERIOD_NS(T)
    ) dut (
        .clk_word(clk_word), .clk_ph(4'b0), .rst_n(rst_n),
        .enable(enable), .clear(clear), .dco_en(dco_en),
        .serial_out(serial), .data_valid(dv), .nibble_dbg(nibble_dbg)
    );
    assign ph_obs = dut.ph_ser;
    // Inertial delay cancels a pending word edge when the ring is stopped.
    // This is a testbench relationship, not an independent ideal clock.
    assign #(T / 8.0) clk_word = ph_obs[3] & dco_en;

    function automatic real abs_real(input real x);
        abs_real = (x < 0.0) ? -x : x;
    endfunction

    // Scalar PRBS reference: never seeded or aligned from DUT observations.
    function automatic [30:0] step_bit(input logic [30:0] s);
        step_bit = {s[29:0], s[30] ^ s[27]};
    endfunction
    function automatic [3:0] peek_word(input logic [30:0] s);
        logic [30:0] tmp;
        begin
            tmp = s;
            for (integer i = 0; i < 4; i++) begin
                peek_word[i] = tmp[30];
                tmp = step_bit(tmp);
            end
        end
    endfunction

    logic [30:0] ref_state = SEED;
    logic [30:0] next_state;
    logic [3:0] expected_word = 4'b0;
    logic expected_valid = 1'b0;
    bit have_word = 1'b0;
    integer next_slot = 0;
    integer checked_bits = 0, all_bits = 0, checked_words = 0;
    integer phase_bits [0:3];
    bit inject_error, inject_x, force_timeout;

    // Model the input contract, including the mux's pre-update word capture.
    // Disable holds LFSR/valid; clear reseeds but does not flush the mux.
    always @(posedge clk_word or negedge rst_n) begin
        if (!rst_n) begin
            ref_state = SEED;
            expected_word = 4'b0;
            expected_valid = 1'b0;
            have_word = 1'b0;
            next_slot = 0;
        end else begin
            if (have_word && next_slot != 4)
                $fatal(1, "TX_PMA_MISSING_BITS: word ended after %0d slots", next_slot);
            next_state = ref_state;
            for (integer i = 0; i < 4; i++) begin
                expected_word[i] = next_state[30];
                next_state = step_bit(next_state);
            end
            if (clear) begin
                ref_state = SEED;
                expected_valid = 1'b0;
            end else if (enable) begin
                ref_state = next_state;
                expected_valid = 1'b1;
            end
            next_slot = 0;
            have_word = 1'b1;
            checked_words++;
        end
        #0.000001;
        if (dv !== expected_valid)
            $fatal(1, "TX_PMA_VALID: expected=%b got=%b", expected_valid, dv);
        if (nibble_dbg !== peek_word(ref_state))
            $fatal(1, "TX_PMA_STATE: expected=%b got=%b", peek_word(ref_state), nibble_dbg);
    end

    task automatic sample_bit(input integer p);
        logic got, wanted;
        bit injected;
        begin
            // Sample before the derived word edge, including in the ph3 UI.
            #(T / 10.0);
            got = serial; // Four-state: X/Z must not collapse to a bit.
            if (!rst_n) begin
                if (got !== 1'b0 || dv !== 1'b0)
                    $fatal(1, "TX_PMA_RESET: serial=%b valid=%b", got, dv);
            end else if (have_word) begin
                if (p != next_slot)
                    $fatal(1, "TX_PMA_BIT_ORDER: expected slot=%0d got=%0d", next_slot, p);
                wanted = expected_word[p];
                injected = (inject_error || inject_x) && expected_valid && checked_bits == 127;
                if (injected) got = inject_x ? 1'bx : ~got;
                if (got !== wanted)
                    $fatal(1, "TX_PMA_DATA: bit=%0d phase=%0d expected=%b got=%b injected=%0d",
                           checked_bits, p, wanted, got, injected);
                if (dv !== expected_valid)
                    $fatal(1, "TX_PMA_VALID_SAMPLE: expected=%b got=%b", expected_valid, dv);
                next_slot++;
                all_bits++;
                if (expected_valid) begin
                    checked_bits++;
                    phase_bits[p]++;
                end
            end
        end
    endtask

    bit timing_on = 1'b0;
    integer raw_events = 0, last_phase = -1;
    logic previous_level [0:3];
    bit have_edge [0:3], have_rise [0:3];
    real last_edge [0:3], last_rise [0:3], last_any_rise;
    real gap_min [0:3], gap_max [0:3];
    integer period_checks [0:3], high_checks [0:3], low_checks [0:3], gap_checks [0:3];

    task automatic record_edge(input integer p);
        real now_ns, width, period_ns, gap;
        begin
            raw_events++;
            if (timing_on) begin
                now_ns = $realtime;
                if (ph_obs[p] !== 1'b0 && ph_obs[p] !== 1'b1)
                    $fatal(1, "TX_PMA_CLOCK_X: phase=%0d", p);
                if (have_edge[p]) begin
                    if (previous_level[p] === ph_obs[p])
                        $fatal(1, "TX_PMA_CLOCK_EDGE: phase=%0d", p);
                    width = now_ns - last_edge[p];
                    if (abs_real(width - T/2.0) > TIME_TOL)
                        $fatal(1, "TX_PMA_WIDTH: phase=%0d level=%b width=%0.6f expected=%0.6f",
                               p, previous_level[p], width, T/2.0);
                    if (previous_level[p]) high_checks[p]++;
                    else low_checks[p]++;
                end
                last_edge[p] = now_ns;
                previous_level[p] = ph_obs[p];
                have_edge[p] = 1'b1;
                if (ph_obs[p] === 1'b1) begin
                    if (have_rise[p]) begin
                        period_ns = now_ns - last_rise[p];
                        if (abs_real(period_ns - T) > TIME_TOL)
                            $fatal(1, "TX_PMA_PERIOD: phase=%0d period=%0.6f expected=%0.6f", p, period_ns, T);
                        period_checks[p]++;
                    end
                    if (last_phase >= 0) begin
                        if (p != (last_phase + 1) % 4)
                            $fatal(1, "TX_PMA_PHASE_ORDER: previous=%0d current=%0d", last_phase, p);
                        gap = now_ns - last_any_rise;
                        if (abs_real(gap - T/4.0) > GAP_TOL)
                            $fatal(1, "TX_PMA_GAP: phase=%0d gap=%0.6f expected=%0.6f tolerance=%0.6f",
                                   p, gap, T/4.0, GAP_TOL);
                        if (gap < gap_min[p]) gap_min[p] = gap;
                        if (gap > gap_max[p]) gap_max[p] = gap;
                        gap_checks[p]++;
                    end
                    last_rise[p] = now_ns;
                    have_rise[p] = 1'b1;
                    last_any_rise = now_ns;
                    last_phase = p;
                end
            end
        end
    endtask

    for (genvar p = 0; p < 4; p++) begin : g_check
        always @(ph_obs[p]) record_edge(p);
        always @(posedge ph_obs[p]) sample_bit(p);
    end

    task automatic start_timing;
        begin
            for (integer p = 0; p < 4; p++) begin
                have_edge[p] = 1'b0;
                have_rise[p] = 1'b0;
            end
            last_phase = -1;
            timing_on = 1'b1;
        end
    endtask

    task automatic check_quiet(input real duration);
        integer before_edges;
        begin
            before_edges = raw_events;
            if ((^ph_obs) === 1'bx)
                $fatal(1, "TX_PMA_GATED_X: phases=%b", ph_obs);
            #duration;
            if (raw_events != before_edges || clk_word !== 1'b0)
                $fatal(1, "TX_PMA_GATED: clock activity while disabled");
        end
    endtask

    // Controls change after the last sample, before the next word load.
    task automatic word_boundary;
        begin
            @(posedge ph_obs[3]);
            #(T * 0.11);
        end
    endtask

    bit [7:0] scenarios_done = 8'b0;
    integer stream_start;
    real restarted_at;
    initial begin
        rst_n = 1'b0;
        inject_error = $test$plusargs("INJECT_ERROR");
        inject_x = $test$plusargs("INJECT_X");
        force_timeout = $test$plusargs("FORCE_TIMEOUT");
        if (NBITS <= 0 || `PMA_RATE_MHZ <= 0)
            $fatal(1, "TX_PMA_CONFIG: NBITS and PMA_RATE_MHZ must be positive");
        for (integer p = 0; p < 4; p++) begin
            phase_bits[p] = 0;
            period_checks[p] = 0;
            high_checks[p] = 0;
            low_checks[p] = 0;
            gap_checks[p] = 0;
            gap_min[p] = 1.0e30;
            gap_max[p] = 0.0;
        end
        // Intentional stall before scenarios: only the named watchdog fires.
        if (force_timeout) wait (!force_timeout);

        #(3*T);
        check_quiet(5*T);
        scenarios_done[0] = 1'b1;

        // Abort before the behavioral first edge; no stale delayed work may run.
        dco_en = 1'b1;
        #(T/32.0) dco_en = 1'b0;
        #(3*T);
        check_quiet(2*T);
        scenarios_done[1] = 1'b1;

        dco_en = 1'b1; // delayed enable, after the gated chain has settled
        #(4*T);
        start_timing();
        word_boundary();
        rst_n = 1'b1;
        repeat (4) @(posedge clk_word);
        word_boundary();
        if (dv !== 1'b0) $fatal(1, "TX_PMA_DISABLED_START_VALID");
        scenarios_done[2] = 1'b1;
        enable = 1'b1;
        stream_start = checked_bits;
        wait (checked_bits - stream_start >= NBITS);
        scenarios_done[3] = 1'b1;

        word_boundary();
        enable = 1'b0;
        repeat (8) @(posedge clk_word);
        word_boundary();
        if (dv !== 1'b1) $fatal(1, "TX_PMA_ENABLE_HOLD_VALID");
        enable = 1'b1;
        repeat (8) @(posedge clk_word);
        scenarios_done[4] = 1'b1;

        word_boundary();
        clear = 1'b1;
        enable = 1'b0; // clear has priority even when disabled
        repeat (3) @(posedge clk_word);
        word_boundary();
        if (dv !== 1'b0) $fatal(1, "TX_PMA_CLEAR_VALID");
        clear = 1'b0;
        repeat (4) @(posedge clk_word);
        word_boundary();
        if (dv !== 1'b0) $fatal(1, "TX_PMA_CLEAR_HOLD_VALID");
        enable = 1'b1;
        repeat (16) @(posedge clk_word);
        word_boundary();
        clear = 1'b1; // also check clear priority over an asserted enable
        repeat (2) @(posedge clk_word);
        word_boundary();
        clear = 1'b0;
        repeat (16) @(posedge clk_word);
        scenarios_done[5] = 1'b1;

        word_boundary();
        rst_n = 1'b0;
        #(T/100.0);
        if (serial !== 1'b0 || dv !== 1'b0)
            $fatal(1, "TX_PMA_ASYNC_RESET");
        repeat (3) @(posedge clk_word);
        word_boundary();
        rst_n = 1'b1;
        repeat (16) @(posedge clk_word);
        scenarios_done[6] = 1'b1;

        // Async ring gating can truncate a UI: hold reset across stop/start.
        // The reference reseeds only on this explicit reset (or clear), never
        // by searching for a matching PRBS word after a missing/repeated bit.
        word_boundary();
        rst_n = 1'b0;
        enable = 1'b0;
        timing_on = 1'b0;
        dco_en = 1'b0;
        #(3*T);
        check_quiet(4*T);
        dco_en = 1'b1;
        #(T/32.0) dco_en = 1'b0;
        #(T/32.0);
        restarted_at = $realtime;
        dco_en = 1'b1;
`ifdef TX_CLK4_BEHAVIORAL
        @(posedge ph_obs[0]);
        if (abs_real($realtime - restarted_at - T/4.0) > TIME_TOL)
            $fatal(1, "TX_PMA_RESTART_EPOCH: stale behavioral edge");
`endif
        #(4*T);
        start_timing();
        word_boundary();
        rst_n = 1'b1;
        enable = 1'b1;
        repeat (256) @(posedge clk_word);
        word_boundary();
        scenarios_done[7] = 1'b1;

        if (checked_bits == 0 || checked_bits < NBITS || scenarios_done !== 8'hff || next_slot != 4)
            $fatal(1, "TX_PMA_INCOMPLETE: bits=%0d scenarios=%h slots=%0d", checked_bits, scenarios_done, next_slot);
        for (integer p = 0; p < 4; p++) begin
            if (phase_bits[p] == 0 || period_checks[p] < 10 ||
                high_checks[p] < 10 || low_checks[p] < 10 || gap_checks[p] < 10)
                $fatal(1, "TX_PMA_COVERAGE: phase=%0d", p);
            $display("ph%0d: bits=%0d periods=%0d high=%0d low=%0d gap=%0.6f..%0.6f ns",
                     p, phase_bits[p], period_checks[p], high_checks[p], low_checks[p], gap_min[p], gap_max[p]);
        end
        $display("PASS: tb_tx_prbs31_pma mode=%s rate=%0dMHz checked_bits=%0d all_bits=%0d words=%0d scenarios=%h",
                 MODE, `PMA_RATE_MHZ, checked_bits, all_bits, checked_words, scenarios_done);
        $finish;
    end

    initial begin
        #(T * ($test$plusargs("FORCE_TIMEOUT") ? 20 : NBITS + 1000));
        $fatal(1, "TX_PMA_WATCHDOG: bits=%0d scenarios=%h", checked_bits, scenarios_done);
    end
endmodule
`default_nettype wire
