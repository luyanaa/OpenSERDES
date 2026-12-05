`timescale 1ns/1fs
`default_nettype none

// Behavioral PI: replay completed reference intervals, never extrapolate a stopped ring.
module rx_clk8 #(
    parameter real PERIOD_NS = 2.0,
    parameter real START_T_NS = 1.0,
    parameter real PH_OFF_NS = 0.1875
) (
    input wire DCO_EN,
    input wire rst_n,
    input wire [2:0] pi_code,
    input wire [7:0] pi_frac,
    output logic clk_q,
    output logic [7:0] clk_ph,
    output wire dco_out,
    output wire dco_out_n
);
    localparam real EPS_NS = 0.000001;
    localparam real REF_LATENCY_NS = 1.25 * PERIOD_NS;
    localparam real MIN_PERIOD_NS = 0.75 * PERIOD_NS;
    localparam real MAX_PERIOD_NS = 1.20 * PERIOD_NS;
    localparam int PH_OFF_TICKS = $rtoi(PH_OFF_NS / PERIOD_NS * 2048.0 + 0.5);

`ifdef RX_CLK8_BEHAVIORAL
    reg reference_clock = 0;
    assign dco_out = reference_clock;
    assign dco_out_n = ~reference_clock;
    initial begin
        forever begin
            wait (DCO_EN === 1'b1);
            fork : ideal_reference
                begin
                    #(START_T_NS);
                    forever begin
                        reference_clock = 1;
                        #(PERIOD_NS / 2.0);
                        reference_clock = 0;
                        #(PERIOD_NS / 2.0);
                    end
                end
                begin
                    wait (DCO_EN !== 1'b1);
                end
            join_any
            disable ideal_reference;
            reference_clock = 0;
        end
    end
`else
    wire [7:0] ring_phase;
    PLL_MULTIPHASE_DCO #(
        .PH_W(3), .DELAY_BITS(0), .STEP(6), .CLOSE_LOAD(1), .NSTAGE_ADJ(2)
    ) u_dco (
        .DCO_EN(DCO_EN), .DCO_OUT(dco_out), .DCO_OUT_N(dco_out_n),
        .PHASE(ring_phase), .COARSE(5'd0), .FINE(6'sd0), .ANCHOR()
    );
`endif

    // Hold PI reset through DCO startup/settling; reset does not stop the raw ring.
    wire pi_enable = DCO_EN && rst_n;
    real interval_start [0:3];
    real interval_period [0:3];
    longint interval_id [0:3];
    longint completed_intervals = 0;
    real last_reference = 0.0;
    bit have_reference = 0;
    reg previous_reference = 0;
    reg previous_enable = 0;
    int reference_epoch = 0;
    int publication = 0;

    always @(dco_out or pi_enable) begin : record_reference
        real measured_period;
        int slot;
        if (pi_enable !== 1'b1) begin
            if (previous_enable === 1'b1) reference_epoch++;
            have_reference = 0;
            completed_intervals = 0;
        end else if (dco_out === 1'b1 && previous_reference === 1'b0) begin
            if (have_reference) begin
                measured_period = $realtime - last_reference;
                if (measured_period > MAX_PERIOD_NS) begin
                    // A missing interval is an outage, not a giant phase-interpolation segment.
                    reference_epoch++;
                    completed_intervals = 0;
                end else begin
                    if (measured_period < MIN_PERIOD_NS)
                        $fatal(1, "rx_clk8 reference period outside model range: %0.6f ns", measured_period);
                    slot = completed_intervals % 4;
                    interval_start[slot] = last_reference;
                    interval_period[slot] = measured_period;
                    interval_id[slot] = completed_intervals;
                    completed_intervals++;
                end
            end
            last_reference = $realtime;
            have_reference = 1;
        end
        previous_reference = dco_out;
        previous_enable = pi_enable;
        publication++;
    end

    longint event_tick [0:17];
    bit event_pending [0:17];
    bit active = 0;
    int seen_epoch = -1;
    int exhausted_epoch = -1;
    int applied_code = 0;

    initial begin : interpolate
        int next_event, slot, observed_publication, code, delta, phase;
        longint tick, cycle;
        real deadline, event_time, delay_ns;
        bit mapped;
        clk_q = 0;
        clk_ph = 0;
        if (PERIOD_NS <= 0.0 || PH_OFF_TICKS < 0 || PH_OFF_TICKS >= 256)
            $fatal(1, "rx_clk8 invalid period or sampling offset");
        for (int i = 0; i < 18; i++) event_pending[i] = 0;
        forever begin
            observed_publication = publication;
            if (pi_enable !== 1'b1 || seen_epoch != reference_epoch) begin
                clk_q = 0;
                clk_ph = 0;
                active = 0;
                seen_epoch = reference_epoch;
                for (int i = 0; i < 18; i++) event_pending[i] = 0;
            end
            if (pi_enable === 1'b1 && !active && completed_intervals > 0 &&
                exhausted_epoch != reference_epoch) begin
                if (^{pi_code, pi_frac} === 1'bx)
                    $fatal(1, "rx_clk8 unknown PI code");
                applied_code = {pi_code, pi_frac};
                event_tick[0] = applied_code;
                event_pending[0] = 1;
                active = 1;
            end
            if (active) begin
                deadline = last_reference + REF_LATENCY_NS;
                if ($realtime >= deadline) begin
                    clk_q = 0;
                    clk_ph = 0;
                    active = 0;
                    exhausted_epoch = reference_epoch;
                    for (int i = 0; i < 18; i++) event_pending[i] = 0;
                end else begin
                    next_event = -1;
                    for (int i = 0; i < 18; i++) begin
                        if (event_pending[i]) begin
                            if (next_event < 0) next_event = i;
                            else if (event_tick[i] < event_tick[next_event]) next_event = i;
                        end
                    end
                    mapped = 0;
                    if (next_event >= 0) begin
                        tick = event_tick[next_event];
                        cycle = tick / 2048;
                        if (cycle < completed_intervals) begin
                            slot = cycle % 4;
                            if (interval_id[slot] != cycle)
                                $fatal(1, "rx_clk8 reference history overrun");
                            event_time = interval_start[slot] + REF_LATENCY_NS +
                                (tick % 2048) / 2048.0 * interval_period[slot];
                            mapped = 1;
                            if (event_time < deadline) deadline = event_time;
                        end
                    end
                    if (mapped && event_time <= $realtime + EPS_NS / 2.0) begin
                        if (event_time < $realtime - EPS_NS)
                            $fatal(1, "rx_clk8 attempted a past clock edge");
                        event_pending[next_event] = 0;
                        if (next_event == 0) begin
                            clk_q = 1;
                            event_tick[1] = tick + 1024;
                            event_pending[1] = 1;
                            for (int i = 0; i < 8; i++) begin
                                if (event_pending[2 + 2*i])
                                    $fatal(1, "rx_clk8 overlapping sampling groups");
                                event_tick[2 + 2*i] = tick + PH_OFF_TICKS + 256*i;
                                event_pending[2 + 2*i] = 1;
                            end
                            // The loop's NBA phase update affects the next group, including code wrap.
                            #EPS_NS;
                            if (pi_enable === 1'b1 && seen_epoch == reference_epoch) begin
                                if (^{pi_code, pi_frac} === 1'bx)
                                    $fatal(1, "rx_clk8 unknown PI code");
                                code = {pi_code, pi_frac};
                                delta = code - applied_code;
                                if (delta > 1024) delta -= 2048;
                                if (delta <= -1024) delta += 2048;
                                if (2048 + delta <= PH_OFF_TICKS + 7*256)
                                    $fatal(1, "rx_clk8 PI advance overlaps last sample");
                                applied_code = code;
                                event_tick[0] = tick + 2048 + delta;
                                event_pending[0] = 1;
                            end
                        end else if (next_event == 1) begin
                            clk_q = 0;
                        end else begin
                            phase = (next_event - 2) / 2;
                            if (next_event % 2 == 0) begin
                                clk_ph[phase] = 1;
                                event_tick[next_event + 1] = tick + 256;
                                event_pending[next_event + 1] = 1;
                            end else begin
                                clk_ph[phase] = 0;
                            end
                        end
                    end else begin
                        delay_ns = deadline - $realtime;
                        fork : await_reference_or_edge
                            begin #(delay_ns); end
                            begin wait (publication != observed_publication); end
                        join_any
                        disable await_reference_or_edge;
                    end
                end
            end else begin
                wait (publication != observed_publication);
            end
        end
    end
endmodule
`default_nettype wire
