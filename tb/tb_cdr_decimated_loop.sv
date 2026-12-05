`timescale 1ns/1ps
`default_nettype none

module tb_cdr_decimated_loop #(
    parameter bit CLK_FOLLOW = 1'b1,
    parameter int DECIM = 16,
    parameter int LEAK_UI_BITS = $clog2(DECIM) + 2,
    parameter int LOCK_STALE_BITS = $clog2(DECIM) + 3,
    parameter int LOCK_EDGES = 3
);
    localparam int WIN_CYC = DECIM / 4;
    localparam int FREQ_FRAC = 8;
    localparam int FREQ_LIMIT = CLK_FOLLOW ? 16 : 128;
    localparam int ACQUIRE_WINDOWS = (LOCK_EDGES < 1) ? 1 : LOCK_EDGES;
    localparam int STALE_WINDOWS = (LOCK_STALE_BITS > $clog2(DECIM))
        ? (1 << (LOCK_STALE_BITS - $clog2(DECIM))) : 1;
    localparam int LEAK_WINDOWS = (LEAK_UI_BITS > $clog2(DECIM))
        ? (1 << (LEAK_UI_BITS - $clog2(DECIM))) : 1;
    localparam int PAUSE_CYCLES = (STALE_WINDOWS + LEAK_WINDOWS + 2) * WIN_CYC;

    logic clk_q = 1'b0;
    logic rst_n = 1'b0;
    logic enable = 1'b0;
    logic signed [3:0] vote = 4'sd0;
    logic vote_valid = 1'b0;
    logic [2:0] phase_init = 3'd0;
    wire [2:0] pi_code, slip_pi;
    wire [FREQ_FRAC-1:0] pi_frac;
    wire lock, lock_stale, slip_evt;
    wire [1:0] slip_drop, slip_insert;
    wire signed [12:0] freq_trim;

    cdr_decimated_loop #(
        .CLK_FOLLOW(CLK_FOLLOW), .DECIM(DECIM), .FREQ_FRAC(FREQ_FRAC),
        .LEAK_UI_BITS(LEAK_UI_BITS), .LOCK_STALE_BITS(LOCK_STALE_BITS),
        .LOCK_EDGES(LOCK_EDGES)
    ) dut (
        .clk_q(clk_q), .rst_n(rst_n), .enable(enable),
        .vote(vote), .vote_valid(vote_valid), .phase_init(phase_init),
        .pi_code(pi_code), .pi_frac(pi_frac), .lock(lock),
        .lock_stale(lock_stale), .slip_evt(slip_evt), .slip_pi(slip_pi),
        .slip_drop(slip_drop), .slip_insert(slip_insert), .freq_trim(freq_trim)
    );

    always #5 clk_q = ~clk_q;

    int window_cycles, window_sum;
    bit window_has_vote;
    bit pending_exists, pending_has_vote;
    int pending_sum;
    int expected_freq, empty_run, acquired_windows;
    bit expected_lock, expected_stale;
    logic [17:0] previous_phase_and_tag;
    int checked_cycles = 0;
    int checked_windows = 0;
    int positive_leaks = 0;
    int negative_leaks = 0;
    int stale_entries = 0;
    int acquisitions = 0;
    int disabled_cycles = 0;

    // Reference uses port samples and an unbounded consecutive-empty count.
    task automatic consume_window(input bit has_vote, input int sum);
        checked_windows++;
        if (has_vote) begin
            empty_run = 0;
            expected_stale = 0;
            if (sum > 0) expected_freq++;
            if (sum < 0) expected_freq--;
            if (expected_freq > FREQ_LIMIT) expected_freq = FREQ_LIMIT;
            if (expected_freq < -FREQ_LIMIT) expected_freq = -FREQ_LIMIT;
            acquired_windows++;
            if (acquired_windows >= ACQUIRE_WINDOWS) begin
                if (!expected_lock) acquisitions++;
                expected_lock = 1;
            end
        end else begin
            empty_run++;
            if (empty_run >= STALE_WINDOWS) begin
                if (!expected_stale) stale_entries++;
                expected_stale = 1;
                expected_lock = 0;
                acquired_windows = 0;
            end
            if (LEAK_UI_BITS >= 0 && (empty_run % LEAK_WINDOWS) == 0) begin
                if (expected_freq > 0) begin
                    expected_freq--;
                    positive_leaks++;
                end else if (expected_freq < 0) begin
                    expected_freq++;
                    negative_leaks++;
                end
            end
        end
    endtask

    always @(posedge clk_q) begin
        if (!rst_n) begin
            window_cycles = 0;
            window_sum = 0;
            window_has_vote = 0;
            pending_exists = 0;
            pending_has_vote = 0;
            pending_sum = 0;
            expected_freq = 0;
            empty_run = 0;
            acquired_windows = 0;
            expected_lock = 0;
            expected_stale = 0;
        end else if (enable) begin
            window_cycles++;
            if (vote_valid) begin
                window_sum += int'($signed(vote));
                window_has_vote = 1;
            end
            if (window_cycles == WIN_CYC) begin
                // CLK_FOLLOW has one completed-window decision delay; rotator has none.
                if (CLK_FOLLOW) begin
                    if (pending_exists) consume_window(pending_has_vote, pending_sum);
                    pending_exists = 1;
                    pending_has_vote = window_has_vote;
                    pending_sum = window_sum;
                end else begin
                    consume_window(window_has_vote, window_sum);
                end
                window_cycles = 0;
                window_sum = 0;
                window_has_vote = 0;
            end
        end
        #1;
        checked_cycles++;
        if (lock !== expected_lock || lock_stale !== expected_stale ||
            int'($signed(freq_trim)) !== expected_freq)
            $fatal(1, "cycle=%0d windows=%0d empty=%0d acquired=%0d: lock/stale/freq=%b/%b/%0d expected=%b/%b/%0d",
                   checked_cycles, checked_windows, empty_run, acquired_windows,
                   lock, lock_stale, $signed(freq_trim),
                   expected_lock, expected_stale, expected_freq);
        if (!rst_n) begin
            if (pi_code !== phase_init || pi_frac !== 8'd0 || slip_evt !== 1'b0)
                $fatal(1, "reset did not restore phase or clear slip_evt");
        end else if (!enable) begin
            disabled_cycles++;
            if (slip_evt !== 1'b0)
                $fatal(1, "disabled cycle stretched slip_evt");
            if ({pi_code, pi_frac, slip_pi, slip_drop, slip_insert} !== previous_phase_and_tag)
                $fatal(1, "disabled cycle changed phase or slip metadata");
        end
        // Supplemental internal check: saturation is not visible through sticky stale.
        if (rst_n && expected_stale && int'(dut.stale_cnt_q) !== STALE_WINDOWS - 1)
            $fatal(1, "stale counter did not saturate: got %0d expected %0d",
                   dut.stale_cnt_q, STALE_WINDOWS - 1);
        previous_phase_and_tag = {pi_code, pi_frac, slip_pi, slip_drop, slip_insert};
    end

    task automatic tick(input bit run, input bit valid_vote, input int value);
        @(negedge clk_q);
        enable = run;
        vote_valid = valid_vote;
        vote = 4'(value);
        @(posedge clk_q);
        #2;
    endtask

    task automatic send_window(input bit has_vote, input int value, input int slot = 0);
        for (int c = 0; c < WIN_CYC; c++)
            tick(1, has_vote && c == slot, c == slot ? value : -4);
    endtask

    task automatic pause_loop(input int cycles);
        for (int c = 0; c < cycles; c++)
            tick(0, 1, (c % 2) != 0 ? 4 : -4);
    endtask

    task automatic reset_loop(input logic [2:0] initial_phase);
        @(negedge clk_q);
        phase_init = initial_phase;
        enable = 0;
        vote_valid = 0;
        rst_n = 1;
        #1;
        rst_n = 0;
        #1;
        if (lock !== 1'b0 || lock_stale !== 1'b0 || freq_trim !== 13'sd0 ||
            pi_code !== initial_phase || pi_frac !== 8'd0 || slip_evt !== 1'b0)
            $fatal(1, "asynchronous reset failed");
        repeat (2) @(posedge clk_q);
        @(negedge clk_q);
        rst_n = 1;
    endtask

    task automatic check_signed_leak(input int direction);
        reset_loop(direction > 0 ? 3'd1 : 3'd6);
        repeat (FREQ_LIMIT + 3 + int'(CLK_FOLLOW))
            send_window(1, 4 * direction, WIN_CYC - 1);
        if (int'($signed(freq_trim)) != direction * FREQ_LIMIT)
            $fatal(1, "failed to reach signed frequency clamp");
        repeat ((FREQ_LIMIT + 2) * LEAK_WINDOWS + STALE_WINDOWS + int'(CLK_FOLLOW))
            send_window(0, 4);
        if (int'($signed(freq_trim)) != ((LEAK_UI_BITS >= 0) ? 0 : direction * FREQ_LIMIT))
            $fatal(1, "signed leakage failed to stop at zero or remain disabled");
        repeat (ACQUIRE_WINDOWS + int'(CLK_FOLLOW)) send_window(1, 0);
    endtask

    initial begin : stimulus
        bit saw_slip;
        if (DECIM != 4 && DECIM != 16)
            $fatal(1, "this regression expects DECIM=4 or DECIM=16");

        // Empty startup must not consume a fictitious pipelined decision.
        reset_loop(3'd3);
        pause_loop(PAUSE_CYCLES);
        repeat (STALE_WINDOWS + 2 + int'(CLK_FOLLOW)) send_window(0, 4);
        repeat (ACQUIRE_WINDOWS + int'(CLK_FOLLOW)) send_window(1, 0);

        // Valid startup and zero-net votes qualify activity, not phase convergence.
        reset_loop(3'd6);
        repeat (ACQUIRE_WINDOWS + int'(CLK_FOLLOW)) send_window(1, 1);
        repeat (3) send_window(1, 0);
        repeat (3 * (STALE_WINDOWS + LEAK_WINDOWS + ACQUIRE_WINDOWS)) begin
            send_window(0, -4);
            send_window(1, 0, WIN_CYC - 1);
        end
        if (WIN_CYC > 1) begin
            tick(1, 1, 4);
            for (int c = 1; c < WIN_CYC; c++)
                tick(1, c == WIN_CYC - 1, -4);
        end

        // Interrupt droughts one window before each threshold, repeatedly.
        repeat (3) begin
            repeat (STALE_WINDOWS - 1) send_window(0, 4);
            send_window(1, 0);
        end
        repeat (3) begin
            repeat (LEAK_WINDOWS - 1) send_window(0, -4);
            send_window(1, 0);
        end
        repeat (3 * STALE_WINDOWS + int'(CLK_FOLLOW)) send_window(0, 0);
        repeat (ACQUIRE_WINDOWS + int'(CLK_FOLLOW)) send_window(1, 0);

        // A second drought discards even partially completed reacquisition.
        repeat (STALE_WINDOWS + int'(CLK_FOLLOW)) send_window(0, 0);
        repeat (ACQUIRE_WINDOWS - 1) send_window(1, 0);
        repeat (STALE_WINDOWS + int'(CLK_FOLLOW)) send_window(0, 0);
        repeat (ACQUIRE_WINDOWS + int'(CLK_FOLLOW)) send_window(1, 0);

        check_signed_leak(1);
        check_signed_leak(-1);

        // Pause with a pending decision, then within a partially accumulated window.
        reset_loop(3'd0);
        send_window(1, 1);
        pause_loop(PAUSE_CYCLES);
        send_window(0, 4);
        pause_loop(PAUSE_CYCLES);
        send_window(0, -4);
        tick(1, 1, 4);
        pause_loop(PAUSE_CYCLES);
        for (int c = 1; c < WIN_CYC; c++)
            tick(1, c == WIN_CYC - 1, -4);
        tick(1, 1, 0);
        pause_loop(PAUSE_CYCLES);
        for (int c = 1; c < WIN_CYC; c++) tick(1, 0, -4);
        repeat (STALE_WINDOWS + int'(CLK_FOLLOW)) send_window(0, 0);
        pause_loop(PAUSE_CYCLES);
        repeat (ACQUIRE_WINDOWS + int'(CLK_FOLLOW)) send_window(1, 0);

        // Exercise an actual port-generated slip, then disable on its very next cycle.
        saw_slip = 0;
        for (int w = 0; w < 512 && !saw_slip; w++) begin
            send_window(1, 4);
            saw_slip = (slip_evt === 1'b1);
        end
        if (!saw_slip) $fatal(1, "no slip event observed before pause test");
        pause_loop(PAUSE_CYCLES);
        repeat (4) send_window(1, 4);

        // Reset discards a nonzero frequency, pending decision and partial window.
        tick(1, 1, -4);
        reset_loop(3'd5);
        pause_loop(PAUSE_CYCLES);
        repeat (ACQUIRE_WINDOWS + int'(CLK_FOLLOW)) send_window(1, 0);
        repeat (STALE_WINDOWS + int'(CLK_FOLLOW)) send_window(0, 0);
        reset_loop(3'd2);
        repeat (ACQUIRE_WINDOWS + int'(CLK_FOLLOW)) send_window(1, 0);

        if (LEAK_UI_BITS >= 0 && (positive_leaks == 0 || negative_leaks == 0))
            $fatal(1, "both signed leak directions must be exercised");
        if (stale_entries < 3 || acquisitions < 3 || disabled_cycles < PAUSE_CYCLES)
            $fatal(1, "missing drought, reacquisition or pause coverage");
        $display("PASS: tb_cdr_decimated_loop CLK_FOLLOW=%0d DECIM=%0d LEAK_UI_BITS=%0d LOCK_STALE_BITS=%0d LOCK_EDGES=%0d cycles=%0d windows=%0d",
                 CLK_FOLLOW, DECIM, LEAK_UI_BITS, LOCK_STALE_BITS, LOCK_EDGES,
                 checked_cycles, checked_windows);
        $finish;
    end

    initial begin
        #20000000;
        $fatal(1, "tb_cdr_decimated_loop watchdog");
    end
endmodule

`default_nettype wire
