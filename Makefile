IVERILOG ?= iverilog
VVP      ?= vvp
VERILATOR?= verilator
YOSYS    ?= yosys
SV2V     ?= sv2v
PYTHON   ?= python3
SPEC     ?= spec/default.yaml
OUT      ?= out/default
GEN_FLAGS ?=
REPORT   ?= spec/qualification_report.example.json
LEVEL    ?= RTL_FUNCTIONAL
PACKAGE  ?= out/default
REPORTS  ?= $(PACKAGE)/reports
SIGNOFF_LEVEL ?= POST_ROUTE_TIMING
PPA_DB   ?= tech/ppa_measured.yaml
PPA_CSV  ?=
PPA_OUT  ?= tech/ppa_measured.yaml
ACTIVITY_LIB ?= /home/yanlu/.ciel/ciel/sky130/versions/8afc8346a57fe1ab7934ba5a6056ea8b43078e71/sky130A/libs.ref/sky130_fd_sc_hd/lib/sky130_fd_sc_hd__tt_025C_1v80.lib
ACTIVITY_PRIM ?= /home/yanlu/.ciel/ciel/sky130/versions/8afc8346a57fe1ab7934ba5a6056ea8b43078e71/sky130A/libs.ref/sky130_fd_sc_hd/verilog/primitives.v /home/yanlu/.ciel/ciel/sky130/versions/8afc8346a57fe1ab7934ba5a6056ea8b43078e71/sky130A/libs.ref/sky130_fd_sc_hd/verilog/sky130_fd_sc_hd.v
ACTIVITY_OUT ?= $(BUILD)/activity/serializer.json
CTS_LEF ?= /home/yanlu/.ciel/ciel/sky130/versions/8afc8346a57fe1ab7934ba5a6056ea8b43078e71/sky130A/libs.ref/sky130_fd_sc_hd/lef/sky130_fd_sc_hd.lef
CTS_OUT ?= $(BUILD)/cts/half_rate.json
POWER_RUN    ?= build/analog_pnr_sky130/runs/analog_link_signoff
POWER_RECORD ?= $(BUILD)/verify/power_evidence.json
PPA_TECH ?= sky130
PPA_SCL  ?= sky130_fd_sc_hd
PPA_KIND ?= rx
PPA_ARCH ?= source_sync
PPA_RATE ?= 100
VERIFY_PROFILE ?= verification/profiles/stressed.yaml
VERIFY_OUT     ?= $(BUILD)/verify/ber.json
SOC_E2E_PACKAGE ?= out/ci-soc
ANALOG_PACKAGE ?= out/sky130-soc
SOC_E2E_OUT ?= $(BUILD)/verify/soc_e2e.json
SOC_E2E_STRESS_OUT ?= $(BUILD)/verify/soc_e2e_stress.json
VERIFY_PACKAGE ?=
VERIFY_ANALOG_LUT ?=
ANALOG_TECH ?= sky130
ANALOG_LUT ?= $(BUILD)/verify/$(ANALOG_TECH)_lut.json
SKY130_MODEL ?=
ANALOG_MODEL ?= $(SKY130_MODEL)
ANALOG_TX_LOADS ?= 10 50 100 200
ICS55_PDK ?= /grid/icsprout55-pdk
ANALOG_RX_SLEWS ?= 20 50 100 200
PVT_CORNERS ?= tt ss ff sf fs
PVT_VOLTAGES ?= 1.62 1.80 1.98
PVT_TEMPERATURES ?= -40 25 100
PVT_OUT ?= $(BUILD)/verify/sky130_pvt_lut.json
PVT_MARGIN_OUT ?= $(BUILD)/verify/pvt_margin.json
MAGIC_PEX_DIR ?= $(BUILD)/verify/magic_pex
PDK_MC_OUT ?= $(BUILD)/verify/pdk_mc.json
XYCE_GLOBAL_MC_OUT ?= $(BUILD)/verify/xyce_global_mc.json
TIMING_LIB ?=
TIMING_PERIOD_NS ?= 5.0
TIMING_PERIOD2_NS ?= 10.0
TIMING_OUT ?= $(BUILD)/timing_compare.json
MC_SAMPLES ?= 20
MC_OUT ?= $(BUILD)/verify/sky130_mc.json
VERIFY_TX_LOAD_FF ?= 50
VERIFY_JTOL_MIN_AMP_UI ?= 0.10
VERIFY_JTOL_AMPS ?= 0.05 0.10 0.20 0.40
VERIFY_BER_TARGET ?= 1e-3
SKY130_LUT ?= $(BUILD)/verify/sky130_lut.json
SKY130_TX_LOADS ?= 10 50 100 200
SKY130_RX_SLEWS ?= 20 50 100 200

BUILD := build
RTL   := $(wildcard rtl/*.sv)
SV2V_DIR := $(BUILD)/sv2v
SV2V_RTL := $(SV2V_DIR)/rtl.v

.PHONY: phase-model-vector phase-model-rtl all sim lint synth regress gen qualify signoff ppa-import ppa-power-import activity-annotate cts-power clean si-eye si-bathtub si-jtol si-rtl-jtol verify-link analog-pcell-probe analog-pcell-inv analog-pcell-tx analog-pcell-tx-verify analog-pcell-tx-views analog-pcell-tx-1-4-16 analog-pcell-tx-1-4-16-verify analog-pcell-rx-fb analog-pcell-rx-fb-verify analog-pcell-rx-fb-views analog-freepdk45-probe analog-etri050-probe m3-noise m3-holdout m3-closure analog-stdcell-gen analog-macro-gen analog-contracts analog-gds analog-gds-audit analog-views analog-package analog-macro-pex analog-drc analog-rx-dc analog-rx-pvt dll-feasibility dll-lock ics55-drc-lvs mixed-signal-e2e rx-pex-digital-e2e pex-jtol-sweep cross-pdk-pnr ms-phy-baseline phy-link-closure soc-e2e soc-e2e-stress analog-lut sky130-lut analog-lut-demo analog-tech-check sky130-pvt pvt-margin pdk-mc xyce-global-mc magic-pex magic-pex-compare sky130-mc pex-compare lib-catalog timing-compare analog-macro-package

all: sim

$(BUILD):
	mkdir -p $(BUILD)

$(SV2V_RTL): $(RTL) | $(BUILD)
	@command -v $(SV2V) >/dev/null 2>&1 || { \
		echo "error: sv2v not found (install v0.0.12 or set SV2V=/path/to/sv2v)"; \
		echo "  CI installs it; native SystemVerilog is kept for simulation/lint"; \
		exit 1; }
	@mkdir -p $(SV2V_DIR)
	$(SV2V) $(RTL) > $@

$(BUILD)/tb_serializer_lsb: tb/tb_serializer.sv rtl/serializer.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -DTB_LSB_FIRST=1 -o $@ $^

$(BUILD)/tb_serializer_msb: tb/tb_serializer.sv rtl/serializer.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -DTB_LSB_FIRST=0 -o $@ $^

$(BUILD)/tb_serializer_capture: tb/tb_serializer.sv rtl/serializer.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -DTB_LSB_FIRST=1 -DTB_CAPTURE_MODE=1 -o $@ $^

$(BUILD)/tb_serializer_onehot: tb/tb_serializer.sv rtl/serializer.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -DTB_LSB_FIRST=1 -DTB_WORD_ONEHOT=1 -o $@ $^

$(BUILD)/tb_serializer_capture_wide: tb/tb_serializer.sv rtl/serializer.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -DTB_LSB_FIRST=1 -DTB_CAPTURE_MODE=1 -Ptb_serializer.WORDS=8 -Ptb_serializer.DATA_WIDTH=8 -o $@ $^

$(BUILD)/tb_serializer_stream: tb/tb_serializer_stream.sv rtl/serializer_stream.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_serializer_stream_cont: tb/tb_serializer_stream_cont.sv rtl/serializer_stream.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_serializer_hier_2to1: tb/tb_serializer_hier_2to1.sv rtl/serializer_stream.sv rtl/serializer_hier_2to1.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_serializer_half_rate: tb/tb_serializer_half_rate.sv rtl/serializer_stream.sv rtl/serializer_half_rate.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_serializer_pingpong: tb/tb_serializer_pingpong.sv rtl/serializer_pingpong.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_cdr_bang_bang: tb/tb_cdr_bang_bang.sv rtl/cdr_sync.sv rtl/cdr_bang_bang.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_cdr_phase_offset: tb/tb_cdr_phase_offset.sv rtl/cdr_sync.sv rtl/cdr_bang_bang.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_cdr_leak: tb/tb_cdr_leak.sv rtl/cdr_sync.sv rtl/cdr_bang_bang.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_cdr_multiphase: tb/tb_cdr_multiphase.sv rtl/cdr_multiphase.sv tb/dll_sampler_model.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

# The endpoint test compiles the package the generator emits, not the hand-
# written parameters of tb_cdr_bang_bang, so the delivered RTL is the thing
# under test.
BANG_BANG_GEN := $(BUILD)/gen/bang_bang_4x

$(BANG_BANG_GEN)/rtl/serdes_rx_digital.sv: spec/bang_bang_4x.yaml scripts/gen_ip.py
	$(PYTHON) scripts/gen_ip.py --spec spec/bang_bang_4x.yaml --out $(BANG_BANG_GEN) --force --ppa-db $(PPA_DB) $(GEN_FLAGS)

$(BUILD)/tb_rx_endpoint_cdr: tb/tb_rx_endpoint_cdr.sv $(BANG_BANG_GEN)/rtl/serdes_rx_digital.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -I$(BANG_BANG_GEN)/rtl -o $@ tb/tb_rx_endpoint_cdr.sv $(BANG_BANG_GEN)/rtl/*.sv

$(BUILD)/tb_rx_endpoint_dll: tb/tb_rx_endpoint_dll.sv tb/dll_sampler_model.sv $(RTL) | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_dll_sampler: tb/tb_dll_sampler.sv tb/dll_sampler_model.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_deserializer_half_rate: tb/tb_deserializer_half_rate.sv rtl/deserializer_half_rate.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_receiver_pair_sampler: tb/tb_receiver_pair_sampler.sv rtl/receiver_pair_sampler.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

RAW_PCS_RTL := rtl/serdes_raw_pcs_top.sv rtl/serializer_stream.sv \
               rtl/serdes_rx_digital.sv rtl/reset_sync.sv rtl/receiver_sampler.sv \
               rtl/cdr_sync.sv rtl/cdr_oversampling.sv rtl/cdr_adaptive.sv \
               rtl/cdr_bang_bang.sv rtl/cdr_multiphase.sv rtl/comma_align.sv \
               rtl/deserializer.sv rtl/deserializer_word.sv

PIPE_RTL := rtl/serdes_pipe_lite_top.sv rtl/pipe_elastic_buffer.sv \
            rtl/encoder_8b10b.sv rtl/decoder_8b10b.sv $(RAW_PCS_RTL)

$(BUILD)/tb_pipe_elastic_buffer: tb/tb_pipe_elastic_buffer.sv rtl/pipe_elastic_buffer.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_pipe_lite: tb/tb_pipe_lite.sv $(PIPE_RTL) | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_raw_pcs: tb/tb_raw_pcs.sv $(RAW_PCS_RTL) | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -Ptb_raw_pcs.DATA_WIDTH=16 -o $@ $^

$(BUILD)/tb_raw_pcs_32: tb/tb_raw_pcs.sv $(RAW_PCS_RTL) | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -Ptb_raw_pcs.DATA_WIDTH=32 -o $@ $^

$(BUILD)/tb_rx_half_rate: tb/tb_rx_half_rate.sv rtl/reset_sync.sv rtl/cdc_sync.sv rtl/receiver_sampler.sv rtl/comma_align.sv rtl/rx_pair_align.sv rtl/deserializer_half_rate.sv rtl/serdes_rx_half_rate_digital.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_rx_half_rate_32: tb/tb_rx_half_rate.sv rtl/reset_sync.sv rtl/cdc_sync.sv rtl/receiver_sampler.sv rtl/comma_align.sv rtl/rx_pair_align.sv rtl/deserializer_half_rate.sv rtl/serdes_rx_half_rate_digital.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -Ptb_rx_half_rate.DATA_WIDTH=32 -Ptb_rx_half_rate.WORDS=8 -o $@ $^

$(BUILD)/tb_deserializer_lsb: tb/tb_deserializer.sv rtl/deserializer_word.sv rtl/deserializer.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -DTB_LSB_FIRST=1 -o $@ $^

$(BUILD)/tb_deserializer_msb: tb/tb_deserializer.sv rtl/deserializer_word.sv rtl/deserializer.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -DTB_LSB_FIRST=0 -o $@ $^

$(BUILD)/tb_serdes_loopback_lsb: tb/tb_serdes_loopback.sv rtl/serializer.sv rtl/deserializer_word.sv rtl/deserializer.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -DTB_LSB_FIRST=1 -o $@ $^

$(BUILD)/tb_serdes_loopback_msb: tb/tb_serdes_loopback.sv rtl/serializer.sv rtl/deserializer_word.sv rtl/deserializer.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -DTB_LSB_FIRST=0 -o $@ $^

$(BUILD)/tb_serdes_default: tb/tb_serdes_default.sv rtl/serializer.sv rtl/deserializer_word.sv rtl/deserializer.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_serdes_channel: tb/tb_serdes_channel.sv tb/channel_model.sv $(RTL) | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_channel: tb/tb_channel.sv tb/channel_model.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_cdr: tb/tb_cdr.sv rtl/cdr_oversampling.sv rtl/cdr_sync.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_cdr_adaptive: tb/tb_cdr_adaptive.sv rtl/cdr_adaptive.sv rtl/cdr_sync.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_frame_sync: tb/tb_frame_sync.sv rtl/comma_align.sv rtl/deserializer.sv rtl/deserializer_word.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_cdr_bypass: tb/tb_cdr_bypass.sv $(RTL) | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_compat_legacy: tb/tb_compat_legacy.sv rtl/serializer.sv rtl/deserializer_word.sv rtl/deserializer.sv rtl/compat/serializer_unit_cell_1.v rtl/compat/deserialiser_unit_cell_1.v | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_compat_port_order: tb/tb_compat_port_order.sv rtl/serializer.sv rtl/deserializer_word.sv rtl/deserializer.sv rtl/compat/serializer_unit_cell_1.v rtl/compat/deserialiser_unit_cell_1.v | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_apb_csr: tb/tb_apb_csr.sv rtl/apb_csr.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_link_training_fsm: tb/tb_link_training_fsm.sv rtl/link_training_fsm.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_serdes_training: tb/tb_serdes_training.sv $(RTL) | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_serdes_training_loop: tb/tb_serdes_training_loop.sv $(RTL) | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_serdes_training_loop_adapt: tb/tb_serdes_training_loop.sv $(RTL) | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -DTB_CDR_MODE=1 -o $@ $^

$(BUILD)/tb_crc_frame: tb/tb_crc_frame.sv rtl/crc_frame.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_axis_crc: tb/tb_axis_crc.sv rtl/axis_crc_inserter.sv rtl/axis_crc_checker.sv rtl/crc_frame.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_axis_crc_saf: tb/tb_axis_crc_saf.sv rtl/axis_crc_inserter.sv rtl/axis_crc_checker.sv rtl/crc_frame.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_8b10b: tb/tb_8b10b.sv rtl/encoder_8b10b.sv rtl/decoder_8b10b.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_64b66b: tb/tb_64b66b.sv rtl/pcs_64b66b.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_64b66b_gearbox: tb/tb_64b66b_gearbox.sv rtl/pcs_64b66b.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_64b66b_rx: tb/tb_64b66b_rx.sv rtl/pcs_64b66b_rx_gearbox.sv rtl/pcs_64b66b_ctrl_decode.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_64b66b_top: tb/tb_64b66b_top.sv $(RTL) | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_pcs_8b10b: tb/tb_pcs_8b10b.sv rtl/pcs_8b10b_tx.sv rtl/pcs_8b10b_rx.sv rtl/encoder_8b10b.sv rtl/decoder_8b10b.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_pcs_comma_lock: tb/tb_pcs_comma_lock.sv rtl/pcs_8b10b_comma.sv rtl/pcs_64b66b_lock.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_pcs_8b10b_realign: tb/tb_pcs_8b10b_realign.sv rtl/pcs_8b10b_tx.sv rtl/pcs_8b10b_rx.sv rtl/encoder_8b10b.sv rtl/decoder_8b10b.sv rtl/pcs_8b10b_comma.sv rtl/deserializer.sv rtl/deserializer_word.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_pcs_serial_e2e: tb/tb_pcs_serial_e2e.sv tb/channel_model.sv $(RTL) | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_8b10b_kcodes: tb/tb_8b10b_kcodes.sv $(RTL) | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_soc_cdc_training: tb/tb_soc_cdc_training.sv $(RTL) | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_soc_cdc_crc: tb/tb_soc_cdc_crc.sv $(RTL) | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_soc_cdc_word_bist: tb/tb_soc_cdc_word_bist.sv $(RTL) | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_soc_cdc_8b10b: tb/tb_soc_cdc_8b10b.sv $(RTL) | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_axis_frame_packetizer: tb/tb_axis_frame_packetizer.sv rtl/axis_frame_packetizer.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_crc_tx_endpoint: tb/tb_crc_tx_endpoint.sv $(RTL) | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_crc_rx_endpoint: tb/tb_crc_rx_endpoint.sv $(RTL) | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_async_fifo: tb/tb_async_fifo.sv rtl/async_fifo.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_axis_tx_adapter: tb/tb_axis_tx_adapter.sv rtl/axis_tx_adapter.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_axis_rx_adapter: tb/tb_axis_rx_adapter.sv rtl/axis_rx_adapter.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_serdes_tx_axis: tb/tb_serdes_tx_axis.sv rtl/serdes_tx_axis_digital.sv rtl/axis_tx_adapter.sv rtl/serializer_stream.sv rtl/reset_sync.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_serdes_rx_axis: tb/tb_serdes_rx_axis.sv $(RTL) | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_prbs_7: tb/tb_prbs.sv rtl/prbs_gen.sv rtl/prbs_check.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -Ptb_prbs.WIDTH=7 -o $@ $^

$(BUILD)/tb_prbs_15: tb/tb_prbs.sv rtl/prbs_gen.sv rtl/prbs_check.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -Ptb_prbs.WIDTH=15 -o $@ $^

$(BUILD)/tb_prbs_31: tb/tb_prbs.sv rtl/prbs_gen.sv rtl/prbs_check.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -Ptb_prbs.WIDTH=31 -o $@ $^

$(BUILD)/tb_serdes_soc_wrapper: tb/tb_serdes_soc_wrapper.sv $(RTL) | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_serdes_soc_cdc_wrapper: tb/tb_serdes_soc_cdc_wrapper.sv $(RTL) | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_serdes_bist_7: tb/tb_serdes_bist.sv rtl/serdes_bist.sv rtl/prbs_gen.sv rtl/prbs_check.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -Ptb_serdes_bist.WIDTH=7 -o $@ $^

$(BUILD)/tb_serdes_bist_15: tb/tb_serdes_bist.sv rtl/serdes_bist.sv rtl/prbs_gen.sv rtl/prbs_check.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -Ptb_serdes_bist.WIDTH=15 -o $@ $^

$(BUILD)/tb_serdes_bist_31: tb/tb_serdes_bist.sv rtl/serdes_bist.sv rtl/prbs_gen.sv rtl/prbs_check.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -Ptb_serdes_bist.WIDTH=31 -o $@ $^

$(BUILD)/tb_lane_deskew: tb/tb_lane_deskew.sv rtl/lane_deskew.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

# Jitter / phase reference model: the RTL twin of
# verification/channel/phase_model.py.  The vector file is generated by the
# Python model in the same recipe, so the two cannot drift apart.
PHASE_VEC := $(BUILD)/phase_model/vec

$(BUILD)/tb_phase_model: tb/tb_phase_model.sv tb/jitter_clock.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

phase-model-vector: | $(BUILD)
	mkdir -p $(BUILD)/phase_model
	$(PYTHON) -m verification.channel.phase_model --edges 64 --ui-ps 10000 \
		--rj-rms-ui-q 1311 --seed 44257 --out $(PHASE_VEC)_rj.hex
	$(PYTHON) -m verification.channel.phase_model --edges 64 --ui-ps 10000 \
		--sj-peak-ui-q 16384 --sj-freq-hz 5000000 --out $(PHASE_VEC)_sj.hex
	$(PYTHON) -m verification.channel.phase_model --edges 64 --ui-ps 10000 \
		--ppm 150 --out $(PHASE_VEC)_ppm.hex
	$(PYTHON) -m verification.channel.phase_model --edges 64 --ui-ps 10000 \
		--dcd-peak-ui-q 6554 --dcd-alternate --out $(PHASE_VEC)_dcd.hex

# RTL vs Python equivalence, one binary per configuration.
phase-model-rtl: $(BUILD)/tb_phase_model phase-model-vector
	$(IVERILOG) -g2012 -DTB_RJ=1311 -DTB_SEED=44257 -DTB_N_EDGES=64 \
		-o $(BUILD)/tb_phase_rj tb/tb_phase_model.sv tb/jitter_clock.sv
	$(VVP) $(BUILD)/tb_phase_rj +vector=$(PHASE_VEC)_rj.hex
	$(IVERILOG) -g2012 -DTB_SJ=16384 -DTB_SJ_FREQ=5000000 -DTB_N_EDGES=64 \
		-o $(BUILD)/tb_phase_sj tb/tb_phase_model.sv tb/jitter_clock.sv
	$(VVP) $(BUILD)/tb_phase_sj +vector=$(PHASE_VEC)_sj.hex
	$(IVERILOG) -g2012 -DTB_PPM=150 -DTB_N_EDGES=64 \
		-o $(BUILD)/tb_phase_ppm tb/tb_phase_model.sv tb/jitter_clock.sv
	$(VVP) $(BUILD)/tb_phase_ppm +vector=$(PHASE_VEC)_ppm.hex
	$(IVERILOG) -g2012 -DTB_DCD=6554 -DTB_DCD_PATTERN=1 -DTB_N_EDGES=64 \
		-o $(BUILD)/tb_phase_dcd tb/tb_phase_model.sv tb/jitter_clock.sv
	$(VVP) $(BUILD)/tb_phase_dcd +vector=$(PHASE_VEC)_dcd.hex

$(BUILD)/tb_wb_apb_bridge: tb/tb_wb_apb_bridge.sv rtl/wb_apb_bridge.sv \
		rtl/apb_csr.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_wb_axis_fifo: tb/tb_wb_axis_fifo.sv rtl/wb_axis_fifo.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_link_health: tb/tb_link_health.sv rtl/link_watchdog.sv \
		rtl/saturating_counter.sv rtl/clock_cycles.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_tx_ctrl_align: tb/tb_tx_ctrl_align.sv rtl/tx_ctrl_align.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_8b10b_rx_protocol: tb/tb_8b10b_rx_protocol.sv rtl/pcs_8b10b_stream.sv \
		rtl/pcs_8b10b_tx.sv rtl/pcs_8b10b_rx.sv rtl/encoder_8b10b.sv \
		rtl/decoder_8b10b.sv rtl/pcs_8b10b_comma.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_soc_cdc_packetizer: tb/tb_soc_cdc_packetizer.sv $(RTL) | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_lane_width: tb/tb_lane_width.sv rtl/lane_width_negotiator.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_multilane_width: tb/tb_multilane_width.sv $(RTL) | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_multilane_axis: tb/tb_multilane_axis.sv $(RTL) | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_multilane_top: tb/tb_multilane_top.sv $(RTL) | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

$(BUILD)/tb_serdes_bist_word: tb/tb_serdes_bist_word.sv rtl/prbs_word_gen.sv rtl/prbs_word_check.sv rtl/serializer_stream.sv rtl/deserializer.sv rtl/deserializer_word.sv | $(BUILD)
	$(IVERILOG) -g2012 -Wall -s $(basename $(notdir $<)) -o $@ $^

SIM_BINS := $(BUILD)/tb_serializer_lsb $(BUILD)/tb_serializer_msb \
            $(BUILD)/tb_serializer_capture $(BUILD)/tb_serializer_onehot \
            $(BUILD)/tb_serializer_capture_wide $(BUILD)/tb_serializer_stream $(BUILD)/tb_serializer_stream_cont \
            $(BUILD)/tb_serializer_hier_2to1 $(BUILD)/tb_serializer_half_rate \
            $(BUILD)/tb_serializer_pingpong $(BUILD)/tb_cdr_bang_bang \
            $(BUILD)/tb_cdr_phase_offset $(BUILD)/tb_cdr_leak \
            $(BUILD)/tb_cdr_multiphase $(BUILD)/tb_dll_sampler \
            $(BUILD)/tb_rx_endpoint_cdr \
            $(BUILD)/tb_rx_endpoint_dll \
            $(BUILD)/tb_deserializer_half_rate $(BUILD)/tb_receiver_pair_sampler \
            $(BUILD)/tb_rx_half_rate $(BUILD)/tb_rx_half_rate_32 \
            $(BUILD)/tb_raw_pcs $(BUILD)/tb_raw_pcs_32 \
            $(BUILD)/tb_pipe_lite $(BUILD)/tb_pipe_elastic_buffer \
            $(BUILD)/tb_deserializer_lsb $(BUILD)/tb_deserializer_msb \
            $(BUILD)/tb_serdes_loopback_lsb $(BUILD)/tb_serdes_loopback_msb \
            $(BUILD)/tb_serdes_default $(BUILD)/tb_serdes_channel $(BUILD)/tb_channel \
            $(BUILD)/tb_cdr $(BUILD)/tb_cdr_adaptive $(BUILD)/tb_frame_sync \
            $(BUILD)/tb_cdr_bypass $(BUILD)/tb_compat_legacy $(BUILD)/tb_compat_port_order \
            $(BUILD)/tb_apb_csr $(BUILD)/tb_async_fifo \
            $(BUILD)/tb_link_training_fsm $(BUILD)/tb_crc_frame \
            $(BUILD)/tb_axis_crc $(BUILD)/tb_axis_crc_saf $(BUILD)/tb_8b10b $(BUILD)/tb_64b66b \
            $(BUILD)/tb_64b66b_gearbox $(BUILD)/tb_64b66b_rx \
            $(BUILD)/tb_64b66b_top $(BUILD)/tb_pcs_8b10b \
            $(BUILD)/tb_pcs_comma_lock $(BUILD)/tb_pcs_8b10b_realign \
            $(BUILD)/tb_pcs_serial_e2e $(BUILD)/tb_8b10b_kcodes \
            $(BUILD)/tb_crc_tx_endpoint $(BUILD)/tb_crc_rx_endpoint \
            $(BUILD)/tb_soc_cdc_training $(BUILD)/tb_soc_cdc_crc \
            $(BUILD)/tb_soc_cdc_word_bist $(BUILD)/tb_soc_cdc_8b10b \
            $(BUILD)/tb_axis_frame_packetizer \
            $(BUILD)/tb_serdes_training $(BUILD)/tb_serdes_training_loop \
            $(BUILD)/tb_serdes_training_loop_adapt \
            $(BUILD)/tb_axis_tx_adapter $(BUILD)/tb_axis_rx_adapter \
            $(BUILD)/tb_serdes_tx_axis $(BUILD)/tb_serdes_rx_axis \
            $(BUILD)/tb_prbs_7 $(BUILD)/tb_prbs_15 $(BUILD)/tb_prbs_31 \
            $(BUILD)/tb_serdes_soc_wrapper $(BUILD)/tb_serdes_soc_cdc_wrapper \
            $(BUILD)/tb_serdes_bist_7 $(BUILD)/tb_serdes_bist_15 $(BUILD)/tb_serdes_bist_31 \
            $(BUILD)/tb_serdes_bist_word \
            $(BUILD)/tb_lane_deskew $(BUILD)/tb_multilane_top \
            $(BUILD)/tb_multilane_axis $(BUILD)/tb_soc_cdc_packetizer \
            $(BUILD)/tb_lane_width $(BUILD)/tb_multilane_width \
            $(BUILD)/tb_wb_apb_bridge $(BUILD)/tb_wb_axis_fifo \
            $(BUILD)/tb_link_health $(BUILD)/tb_tx_ctrl_align \
            $(BUILD)/tb_8b10b_rx_protocol

.PHONY: sim-pma
sim-pma:
	IVERILOG="$(IVERILOG)" VVP="$(VVP)" $(PYTHON) -m unittest verification.tests.test_pma -v

sim: $(SIM_BINS) sim-pma
	$(VVP) $(BUILD)/tb_serializer_lsb
	$(VVP) $(BUILD)/tb_serializer_msb
	$(VVP) $(BUILD)/tb_serializer_capture
	$(VVP) $(BUILD)/tb_serializer_onehot
	$(VVP) $(BUILD)/tb_serializer_capture_wide
	$(VVP) $(BUILD)/tb_serializer_stream
	$(VVP) $(BUILD)/tb_serializer_stream_cont
	$(VVP) $(BUILD)/tb_serializer_hier_2to1
	$(VVP) $(BUILD)/tb_serializer_half_rate
	$(VVP) $(BUILD)/tb_serializer_pingpong
	$(VVP) $(BUILD)/tb_cdr_bang_bang
	$(VVP) $(BUILD)/tb_cdr_phase_offset
	$(VVP) $(BUILD)/tb_cdr_leak
	$(VVP) $(BUILD)/tb_cdr_multiphase
	$(VVP) $(BUILD)/tb_cdr_multiphase +PPM=700
	$(VVP) $(BUILD)/tb_dll_sampler
	$(VVP) $(BUILD)/tb_rx_endpoint_cdr
	$(VVP) $(BUILD)/tb_rx_endpoint_cdr +PPM=700
	$(VVP) $(BUILD)/tb_rx_endpoint_cdr +PPM=-700
	$(VVP) $(BUILD)/tb_rx_endpoint_dll
	$(VVP) $(BUILD)/tb_rx_endpoint_dll +PPM=700
	$(VVP) $(BUILD)/tb_rx_endpoint_dll +PPM=-700
	$(VVP) $(BUILD)/tb_deserializer_half_rate
	$(VVP) $(BUILD)/tb_receiver_pair_sampler
	$(VVP) $(BUILD)/tb_rx_half_rate
	$(VVP) $(BUILD)/tb_rx_half_rate_32
	$(VVP) $(BUILD)/tb_raw_pcs
	$(VVP) $(BUILD)/tb_raw_pcs_32
	$(VVP) $(BUILD)/tb_pipe_elastic_buffer
	$(VVP) $(BUILD)/tb_pipe_lite
	$(VVP) $(BUILD)/tb_deserializer_lsb
	$(VVP) $(BUILD)/tb_deserializer_msb
	$(VVP) $(BUILD)/tb_serdes_loopback_lsb
	$(VVP) $(BUILD)/tb_serdes_loopback_msb
	$(VVP) $(BUILD)/tb_serdes_default
	$(VVP) $(BUILD)/tb_serdes_channel
	$(VVP) $(BUILD)/tb_channel
	$(VVP) $(BUILD)/tb_cdr
	$(VVP) $(BUILD)/tb_cdr_adaptive
	$(VVP) $(BUILD)/tb_frame_sync
	$(VVP) $(BUILD)/tb_cdr_bypass
	$(VVP) $(BUILD)/tb_compat_legacy
	$(VVP) $(BUILD)/tb_compat_port_order
	$(VVP) $(BUILD)/tb_apb_csr
	$(VVP) $(BUILD)/tb_async_fifo
	$(VVP) $(BUILD)/tb_link_training_fsm
	$(VVP) $(BUILD)/tb_crc_frame
	$(VVP) $(BUILD)/tb_axis_crc
	$(VVP) $(BUILD)/tb_axis_crc_saf
	$(VVP) $(BUILD)/tb_8b10b
	$(VVP) $(BUILD)/tb_64b66b
	$(VVP) $(BUILD)/tb_64b66b_gearbox
	$(VVP) $(BUILD)/tb_64b66b_rx
	$(VVP) $(BUILD)/tb_64b66b_top
	$(VVP) $(BUILD)/tb_pcs_8b10b
	$(VVP) $(BUILD)/tb_pcs_comma_lock
	$(VVP) $(BUILD)/tb_pcs_8b10b_realign
	$(VVP) $(BUILD)/tb_pcs_serial_e2e
	$(VVP) $(BUILD)/tb_8b10b_kcodes
	$(VVP) $(BUILD)/tb_crc_tx_endpoint
	$(VVP) $(BUILD)/tb_crc_rx_endpoint
	$(VVP) $(BUILD)/tb_soc_cdc_training
	$(VVP) $(BUILD)/tb_soc_cdc_crc
	$(VVP) $(BUILD)/tb_soc_cdc_word_bist
	$(VVP) $(BUILD)/tb_serdes_training
	$(VVP) $(BUILD)/tb_serdes_training_loop
	$(VVP) $(BUILD)/tb_serdes_training_loop_adapt
	$(VVP) $(BUILD)/tb_axis_tx_adapter
	$(VVP) $(BUILD)/tb_axis_rx_adapter
	$(VVP) $(BUILD)/tb_serdes_tx_axis
	$(VVP) $(BUILD)/tb_serdes_rx_axis
	$(VVP) $(BUILD)/tb_prbs_7
	$(VVP) $(BUILD)/tb_prbs_15
	$(VVP) $(BUILD)/tb_prbs_31
	$(VVP) $(BUILD)/tb_serdes_soc_wrapper
	$(VVP) $(BUILD)/tb_serdes_soc_cdc_wrapper
	$(VVP) $(BUILD)/tb_serdes_bist_7
	$(VVP) $(BUILD)/tb_serdes_bist_15
	$(VVP) $(BUILD)/tb_serdes_bist_31
	$(VVP) $(BUILD)/tb_serdes_bist_word
	$(VVP) $(BUILD)/tb_lane_deskew
	$(VVP) $(BUILD)/tb_multilane_top
	$(VVP) $(BUILD)/tb_multilane_axis
	$(VVP) $(BUILD)/tb_soc_cdc_packetizer
	$(VVP) $(BUILD)/tb_lane_width
	$(VVP) $(BUILD)/tb_multilane_width
	$(VVP) $(BUILD)/tb_wb_apb_bridge
	$(VVP) $(BUILD)/tb_wb_axis_fifo
	$(VVP) $(BUILD)/tb_link_health
	$(VVP) $(BUILD)/tb_tx_ctrl_align
	$(VVP) $(BUILD)/tb_8b10b_rx_protocol

lint:
	$(VERILATOR) --lint-only -Wall --top-module serdes_digital_top $(RTL)
	$(VERILATOR) --lint-only -Wall --top-module serdes_8b10b_top $(RTL)
	$(VERILATOR) --lint-only -Wall --top-module serdes_64b66b_top $(RTL)
	$(VERILATOR) --lint-only -Wall --top-module serdes_tx_digital $(RTL)
	$(VERILATOR) --lint-only -Wall --top-module serdes_tx_stream_digital $(RTL)
	$(VERILATOR) --lint-only -Wall --top-module serdes_rx_digital $(RTL)
	$(VERILATOR) --lint-only -Wall --top-module cdr_oversampling $(RTL)
	$(VERILATOR) --lint-only -Wall --top-module cdr_adaptive $(RTL)
	$(VERILATOR) --lint-only -Wall --top-module cdr_multiphase $(RTL)
	$(VERILATOR) --lint-only -Wall --top-module serializer_stream $(RTL)
	$(VERILATOR) --lint-only -Wall --top-module serializer_hier_2to1 $(RTL)
	$(VERILATOR) --lint-only -Wall --top-module serializer_half_rate $(RTL)
	$(VERILATOR) --lint-only -Wall --top-module deserializer_half_rate $(RTL)
	$(VERILATOR) --lint-only -Wall --top-module receiver_pair_sampler $(RTL)
	$(VERILATOR) --lint-only -Wall --top-module comma_align $(RTL)
	$(VERILATOR) --lint-only -Wall --top-module apb_csr $(RTL)
	$(VERILATOR) --lint-only -Wall --top-module async_fifo $(RTL)
	$(VERILATOR) --lint-only -Wall --top-module axis_tx_adapter $(RTL)
	$(VERILATOR) --lint-only -Wall --top-module axis_rx_adapter $(RTL)
	$(VERILATOR) --lint-only -Wall --top-module serdes_tx_axis_digital $(RTL)
	$(VERILATOR) --lint-only -Wall --top-module serdes_rx_axis_digital $(RTL)
	$(VERILATOR) --lint-only -Wall --top-module prbs_gen $(RTL)
	$(VERILATOR) --lint-only -Wall --top-module prbs_check $(RTL)
	$(VERILATOR) --lint-only -Wall --top-module serdes_soc_wrapper $(RTL)
	$(VERILATOR) --lint-only -Wall --top-module serdes_soc_cdc_wrapper $(RTL)
	$(VERILATOR) --lint-only -Wall --top-module serdes_bist $(RTL)
	$(VERILATOR) --lint-only -Wall --top-module bist_snapshot $(RTL)
	$(VERILATOR) --lint-only -Wall --top-module prbs_word_gen rtl/prbs_word_gen.sv
	$(VERILATOR) --lint-only -Wall --top-module prbs_word_check rtl/prbs_word_check.sv
	$(VERILATOR) --lint-only -Wall --top-module serializer_unit_cell_1 rtl/serializer.sv rtl/compat/serializer_unit_cell_1.v
	$(VERILATOR) --lint-only -Wall --top-module deserialiser_unit_cell_1 rtl/deserializer_word.sv rtl/deserializer.sv rtl/compat/deserialiser_unit_cell_1.v

synth: $(SV2V_RTL)
	$(YOSYS) -q -p "read_verilog $(SV2V_RTL); synth -top serializer; stat"
	$(YOSYS) -q -p "read_verilog $(SV2V_RTL); synth -top serializer_stream; stat"
	$(YOSYS) -q -p "read_verilog $(SV2V_RTL); synth -top serializer_hier_2to1; stat"
	$(YOSYS) -q -p "read_verilog $(SV2V_RTL); synth -top serializer_half_rate; stat"
	$(YOSYS) -q -p "read_verilog $(SV2V_RTL); synth -top deserializer_half_rate; stat"
	$(YOSYS) -q -p "read_verilog $(SV2V_RTL); synth -top receiver_pair_sampler; stat"
	$(YOSYS) -q -p "read_verilog $(SV2V_RTL); synth -top deserializer; stat"
	$(YOSYS) -q -p "read_verilog $(SV2V_RTL); synth -top cdr_oversampling; stat"
	$(YOSYS) -q -p "read_verilog $(SV2V_RTL); synth -top cdr_adaptive; stat"
	$(YOSYS) -q -p "read_verilog $(SV2V_RTL); synth -top apb_csr; stat"
	$(YOSYS) -q -p "read_verilog $(SV2V_RTL); synth -top async_fifo; stat"
	$(YOSYS) -q -p "read_verilog $(SV2V_RTL); synth -top axis_tx_adapter; stat"
	$(YOSYS) -q -p "read_verilog $(SV2V_RTL); synth -top axis_rx_adapter; stat"
	$(YOSYS) -q -p "read_verilog $(SV2V_RTL); synth -top serdes_tx_axis_digital; stat"
	$(YOSYS) -q -p "read_verilog $(SV2V_RTL); synth -top serdes_rx_axis_digital; stat"
	$(YOSYS) -q -p "read_verilog $(SV2V_RTL); synth -top prbs_check; stat"
	$(YOSYS) -q -p "read_verilog $(SV2V_RTL); synth -top serdes_soc_wrapper; stat"
	$(YOSYS) -q -p "read_verilog $(SV2V_RTL); synth -top serdes_soc_cdc_wrapper; stat"
	$(YOSYS) -q -p "read_verilog $(SV2V_RTL); synth -top serdes_bist; stat"
	$(YOSYS) -q -p "read_verilog $(SV2V_RTL); synth -top bist_snapshot; stat"
	$(YOSYS) -q -p "read_verilog $(SV2V_RTL); synth -top prbs_word_check; stat"
	$(YOSYS) -q -p "read_verilog $(SV2V_RTL); synth -top serdes_digital_top; stat"

analog-lut:
	$(PYTHON) verification/analog/extract_lut.py --tech $(ANALOG_TECH) \
		$(if $(ANALOG_MODEL),--model $(ANALOG_MODEL),) \
		--tx-loads-ff $(ANALOG_TX_LOADS) --rx-slews-ps $(ANALOG_RX_SLEWS) --out $(ANALOG_LUT)

sky130-lut:
	$(PYTHON) verification/analog/extract_lut.py --tech sky130 \
		$(if $(ANALOG_MODEL),--model $(ANALOG_MODEL),) \
		--tx-loads-ff $(SKY130_TX_LOADS) --rx-slews-ps $(SKY130_RX_SLEWS) --out $(SKY130_LUT)

analog-lut-demo:
	$(PYTHON) verification/analog/extract_lut.py --tech generic_demo --out $(BUILD)/verify/analog_lut_demo.json

sky130-pvt:
	$(PYTHON) verification/analog/pvt_runner.py --tech sky130 \
		--corners $(PVT_CORNERS) --voltages $(PVT_VOLTAGES) \
		--temperatures $(PVT_TEMPERATURES) --out $(PVT_OUT)

sky130-mc:
	$(PYTHON) verification/analog/mc_runner.py --tech sky130 --samples $(MC_SAMPLES) --out $(MC_OUT)

pex-compare:
	@test -n "$(SCHEM_LUT)" -a -n "$(PEX_LUT)" || { \
		echo "error: set SCHEM_LUT=<lut.json> PEX_LUT=<pex_lut.json>"; exit 1; }
	$(PYTHON) verification/analog/pex_characterize.py \
		--schematic-lut $(SCHEM_LUT) --pex-lut $(PEX_LUT) --out $(PEX_OUT)

timing-compare:
	@test -n "$(TIMING_LIB)" || { \
		echo "error: set TIMING_LIB=<liberty file>"; exit 1; }
	$(PYTHON) scripts/compare_timing.py --liberty $(TIMING_LIB) \
		--tops serializer_stream serializer_hier_2to1 \
		--period-ns $(TIMING_PERIOD_NS) --out $(TIMING_OUT)
	$(PYTHON) scripts/compare_timing.py --liberty $(TIMING_LIB) \
		--tops serializer_half_rate --period-ns $(TIMING_PERIOD_NS) \
		--clock-port clk_bit --clock-port2 clk_word \
		--period2-ns $(TIMING_PERIOD2_NS) --out $(TIMING_OUT).half
	$(PYTHON) scripts/compare_timing.py --liberty $(TIMING_LIB) \
		--tops deserializer --period-ns $(TIMING_PERIOD_NS) \
		--rtl rtl/deserializer.sv --extra-rtl rtl/deserializer_word.sv \
		--clock-port clk --out $(TIMING_OUT).rx_base
	$(PYTHON) scripts/compare_timing.py --liberty $(TIMING_LIB) \
		--tops deserializer_half_rate --period-ns $(TIMING_PERIOD2_NS) \
		--clock-port clk_word --out $(TIMING_OUT).rx_half

lib-catalog:
	$(PYTHON) scripts/library_catalog.py --out $(BUILD)/library_catalog.json --markdown $(BUILD)/library_catalog.md

# Cell-level DRC + LVS for the extra sky130 families in /grid/sky130.
# FAMILY selects one family (default: the hdll mix candidate).
LIBCHECK_FAMILY ?= sky130_fd_sc_hdll
lib-check:
	$(PYTHON) scripts/library_drc_lvs.py --family $(LIBCHECK_FAMILY) --out $(BUILD)/library_checks

# Install a family (or a mixed same-height library) into the ciel sky130A views
# and declare it as a tech.yaml scl variant.  MIX=1 merges hd + hdll.
SKY_LIB_SCL ?= sky130_mix9t
sky-lib-install:
	$(PYTHON) scripts/sky_install_family.py --scl $(SKY_LIB_SCL) \
		--family sky130_fd_sc_hd:installed \
		--family sky130_fd_sc_hdll=/grid/sky130/sky130_fd_sc_hdll \
		--corners tt_025C_1v80,ss_100C_1v60 --install

pvt-margin:
	$(PYTHON) scripts/pvt_margin.py --pvt $(PVT_OUT) --out $(PVT_MARGIN_OUT)

pdk-mc:
	$(PYTHON) verification/analog/pdk_mc.py --mode mismatch --samples 8 --out $(PDK_MC_OUT)

xyce-global-mc:
	$(PYTHON) verification/analog/xyce_global_mc.py --mode global --samples 8 --out $(XYCE_GLOBAL_MC_OUT)

magic-pex:
	$(PYTHON) verification/analog/magic_pex.py --gds legacy/analog/Inverter_Based_Tx/Inv_Transmitter.gds \
		--cell Inv_Transmitter --ports GND,VDD,VIN,VOUT \
		--out $(MAGIC_PEX_DIR)/Inv_Transmitter.pex.spice
	$(PYTHON) verification/analog/magic_pex.py --gds legacy/analog/Receiver_Bypassing_CDR/Receiver.gds \
		--cell Receiver --ports GND,VDD,INP,CLK,OUT_B,OUT \
		--out $(MAGIC_PEX_DIR)/Receiver.pex.spice

magic-pex-compare: magic-pex
	$(PYTHON) verification/analog/magic_pex_compare.py \
		--pex $(MAGIC_PEX_DIR)/Inv_Transmitter.pex.spice \
		--schematic legacy/analog/Inverter_Based_Tx/Full_TX/Inv_Transmitter.sp \
		--top Inv_Transmitter --mode tx --ports GND,VDD,VIN,VOUT \
		--out $(MAGIC_PEX_DIR)/tx_compare.json
	$(PYTHON) verification/analog/magic_pex_compare.py \
		--pex $(MAGIC_PEX_DIR)/Receiver.pex.spice \
		--schematic legacy/analog/Receiver_Bypassing_CDR/Receiver.sp \
		--top Receiver --mode rx --ports GND,VDD,INP,CLK,OUT_B,OUT \
		--out $(MAGIC_PEX_DIR)/rx_compare.json

analog-tech-check:
	$(PYTHON) verification/analog/extract_lut.py --tech $(ANALOG_TECH) --check-tools --out $(BUILD)/verify/$(ANALOG_TECH)_tech_check.json

MACRO_PKG_DIR ?= out/macro_package_3pdk
MACRO_PKG_SPEC ?= verification/analog/macro_package_3pdk.json

# Unified 3-PDK analog macro package.  Regenerates the sky130 generated
# schematic into a stable package source dir, then ingests it plus the two
# verified bespoke rx_macros (gf180, ihp) into one common manifest schema with
# named pins, device models, per-view sha256 and a package-level evidence_hash.
analog-macro-package:
	@mkdir -p $(MACRO_PKG_DIR)/_src/sky130_tx_inv_chain
	/usr/bin/python3 verification/analog/macro_gen.py --tech sky130 \
		--topology tx_inv_chain --stages 1,3,9 \
		--out $(MACRO_PKG_DIR)/_src/sky130_tx_inv_chain
	/usr/bin/python3 verification/analog/macro_pack_3pdk.py \
		--spec $(MACRO_PKG_SPEC) --out $(MACRO_PKG_DIR) \
		--report $(MACRO_PKG_DIR)/package_report.json

analog-gds:
	@mkdir -p $(BUILD)/verify/legacy_gds
	$(PYTHON) verification/analog/prepare_macro_gds.py \
		--src legacy/analog/Inverter_Based_Tx/Inv_Transmitter.gds --dst $(BUILD)/verify/legacy_gds/Inv_Transmitter.gds \
		--name Inv_Transmitter
	$(PYTHON) verification/analog/prepare_macro_gds.py \
		--src legacy/analog/Resistive_FB_inverter/Res_FB_Inv.gds --dst $(BUILD)/verify/legacy_gds/Res_FB_INV.gds \
		--name Resist_FB_INV

analog-gds-audit:
	$(PYTHON) verification/analog/gds_audit.py \
		--gds analog/macros/tx_inv_chain_1_3_9/layout.gds \
		--out $(BUILD)/verify/gds_audit/tx_inv_chain_1_3_9.json
	$(PYTHON) verification/analog/gds_audit.py \
		--gds analog/macros/rx_parallel_inv_macro/layout.gds \
		--out $(BUILD)/verify/gds_audit/rx_parallel_inv_macro.json
	$(PYTHON) verification/analog/gds_audit.py \
		--gds legacy/analog/Resistive_FB_inverter/Res_FB_Inv.gds \
		--out $(BUILD)/verify/gds_audit/rx_res_fb_pmos.json

analog-views:
	$(PYTHON) verification/analog/generate_views.py

analog-package:
	/usr/bin/python3 verification/analog/macro_package.py --package $(ANALOG_PACKAGE)

analog-pcell-probe:
	@echo "run: GDS=<sky130_fd_pr.gds> OUT=/tmp/probe.gds klayout -b -r verification/analog/klayout_pcell_probe.py"

analog-pcell-inv:
	OUT=$(BUILD)/verify/pcell_inv.gds klayout -b -r verification/analog/pya_inverter_probe.py

analog-pcell-tx:
	OUT=$(BUILD)/verify/pcell_tx/tx_pcell.gds klayout -b -r verification/analog/pya_tx_array.py

analog-pcell-tx-verify:
	$(PYTHON) verification/analog/pya_tx_array_verify.py \
		--out $(BUILD)/verify/pcell_tx.json --workdir $(BUILD)/verify/pcell_tx

analog-pcell-tx-views:
	@test -f $(BUILD)/verify/pcell_tx/tx_pcell.gds || $(MAKE) analog-pcell-tx
	IN=$(BUILD)/verify/pcell_tx/tx_pcell.gds \
		LEF_OUT=$(BUILD)/verify/pcell_tx/tx_pcell.lef \
		CDL_OUT=$(BUILD)/verify/pcell_tx/tx_pcell.cdl \
		klayout -b -r verification/analog/pya_tx_array_views.py

analog-pcell-tx-1-4-16:
	TX_STAGES=1,4,16 OUT=$(BUILD)/verify/pcell_tx_1_4_16/tx_pcell.gds klayout -b -r verification/analog/pya_tx_array.py

analog-pcell-tx-1-4-16-verify:
	$(PYTHON) verification/analog/pya_tx_array_verify.py --stages 1,4,16 \
		--out $(BUILD)/verify/pcell_tx_1_4_16.json --workdir $(BUILD)/verify/pcell_tx_1_4_16

analog-pcell-rx-fb:
	OUT=$(BUILD)/verify/pcell_rx_fb/rx_fb_pcell.gds klayout -b -r verification/analog/pya_rx_feedback.py

analog-pcell-rx-fb-verify:
	$(PYTHON) verification/analog/pya_rx_feedback_verify.py \
		--out $(BUILD)/verify/pcell_rx_fb.json --workdir $(BUILD)/verify/pcell_rx_fb

analog-pcell-rx-fb-views:
	@test -f $(BUILD)/verify/pcell_rx_fb/rx_fb_pcell.gds || $(MAKE) analog-pcell-rx-fb
	IN=$(BUILD)/verify/pcell_rx_fb/rx_fb_pcell.gds \
		LEF_OUT=$(BUILD)/verify/pcell_rx_fb/rx_fb_pcell.lef \
		CDL_OUT=$(BUILD)/verify/pcell_rx_fb/rx_fb_pcell.cdl \
		klayout -b -r verification/analog/pya_rx_feedback_views.py

analog-freepdk45-probe:
	$(PYTHON) verification/analog/freepdk45_probe.py

analog-etri050-probe:
	$(PYTHON) verification/analog/etri050_probe.py

m3-noise:
	/usr/bin/python3 verification/analog/m3_noise_sweep.py

m3-holdout:
	/usr/bin/python3 verification/analog/m3_holdout.py \
		--rates 800,1200 --train-bits 64 --val-bits 64 \
		--noise-mv 0,100 --noise-seeds 7 \
		--out $(BUILD)/verify/m3_holdout.json

m3-closure:
	/usr/bin/python3 verification/analog/m3_closure.py \
		--out $(BUILD)/verify/m3_closure.json

analog-stdcell-gen:
	$(PYTHON) verification/analog/stdcell_macro_gen.py --tech sky130 --topology tx_inv_chain \
		--out $(BUILD)/verify/analog_stdcell_gen/tx_inv_chain
	$(PYTHON) verification/analog/stdcell_macro_gen.py --tech sky130 --topology rx_res_fb_inv \
		--out $(BUILD)/verify/analog_stdcell_gen/rx_res_fb_inv

analog-macro-gen:
	@set -e; for T in sky130 gf180mcu ihp_sg13g2 icsprout55 etri050; do \
	  $(PYTHON) verification/analog/macro_gen.py --tech $$T --topology tx_inv_chain \
		--out $(BUILD)/verify/analog_gen/$$T/tx_inv_chain; \
	  $(PYTHON) verification/analog/macro_gen.py --tech $$T --topology rx_res_fb_inv \
		--out $(BUILD)/verify/analog_gen/$$T/rx_res_fb_inv; \
	done

dll-feasibility:
	$(PYTHON) verification/analog/dll_feasibility.py --out $(BUILD)/verify/dll_feasibility.json

dll-lock:
	$(PYTHON) verification/analog/dll_lock.py --out $(BUILD)/verify/dll_lock.json

analog-contracts:
	$(PYTHON) verification/analog/macro_contract.py --validate \
		--out $(BUILD)/verify/analog_contracts.json

analog-drc:
	$(PYTHON) verification/analog/magic_drc.py \
		--gds legacy/analog/Inverter_Based_Tx/Inv_Transmitter.gds --cell Inv_Transmitter \
		--out $(BUILD)/verify/drc/Inv_Transmitter.drc.json
	$(PYTHON) verification/analog/magic_drc.py \
		--gds legacy/analog/Resistive_FB_inverter/Res_FB_Inv.gds --cell Resist_FB_INV \
		--out $(BUILD)/verify/drc/Resist_FB_INV.drc.json

ics55-drc-lvs:
	$(PYTHON) verification/analog/ics55_drc_lvs.py --pdk $(ICS55_PDK) \
		--out $(BUILD)/verify/ics55_drc_lvs.json

analog-macro-pex:
	$(PYTHON) verification/analog/magic_pex.py \
		--gds legacy/analog/Resistive_FB_inverter/Res_FB_Inv.gds \
		--cell Resist_FB_INV --ports GND,VDD,INP,OUT \
		--out $(BUILD)/verify/magic_pex/Resist_FB_INV.pex.spice

analog-rx-dc: analog-macro-pex
	$(PYTHON) verification/analog/macro_characterize.py \
		--corners tt --out $(BUILD)/verify/rx_macro_dc.json

analog-rx-pvt: analog-macro-pex
	$(PYTHON) verification/analog/macro_characterize.py \
		--corners tt ss ff sf fs --mc-samples 4 \
		--out $(BUILD)/verify/rx_macro_pvt.json

mixed-signal-e2e: magic-pex analog-macro-pex
	$(PYTHON) verification/analog/mixed_signal_e2e.py \
		--out $(BUILD)/verify/mixed_signal_e2e.json

MS_PHY_OUT ?= $(BUILD)/verify/ms_phy_baseline.json
MS_PHY_WORKDIR ?= $(BUILD)/verify/ms_phy_baseline

# First mixed-signal PHY baseline: fixed sky130 PDK + rate, then a PVT/noise
# screen through the TX-PEX -> RC-channel -> RX-PEX transient chain.
# MS_PHY_QUICK=1 runs only the nominal baseline point.
ms-phy-baseline: magic-pex analog-macro-pex
	/usr/bin/python3 verification/analog/ms_phy_baseline.py \
		$(if $(MS_PHY_QUICK),--quick,) \
		--bits $(or $(MS_PHY_BITS),32) --phase-len $(or $(MS_PHY_PHASE_LEN),16) \
		--rates $(or $(MS_PHY_RATES),100,200) \
		--vdd-frac $(or $(MS_PHY_VDD_FRAC),0.9,1.0) \
		--temps $(or $(MS_PHY_TEMPS),27,125) \
		--noise-mv $(or $(MS_PHY_NOISE_MV),0) \
		--corners $(or $(MS_PHY_CORNERS),tt,ss,ff,sf,fs) \
		--prbs-seeds $(or $(MS_PHY_PRBS_SEEDS),0x5D) \
		--noise-seeds $(or $(MS_PHY_NOISE_SEEDS),7) \
		--out $(MS_PHY_OUT) --workdir $(MS_PHY_WORKDIR)

# Closed-loop jitter tolerance through the TX/RX PEX chain: the analog
# decisions (with sinusoidal jitter on the TX edges) are replayed into the
# generated package's frame scoreboard.  Jtol sweep points are set with
# JTOL_SJ_UI (space separated amplitudes in UI).
JTOL_SJ_UI ?= 0.0 0.3 0.45 0.6 0.75
JTOL_SJ_FREQ_MHZ ?= 2.0
JTOL_PACKAGE ?= build/gen/bang_bang_4x
# P2: mapped post-route STA/power for the bang-bang RX across every supported
# PDK.  Runs inside the project's LibreLane devshell so the full toolchain is
# pinned; see docs/cross_pdk_pnr.md.
CROSS_PDK_SPEC ?= spec/bang_bang_4x.yaml
CROSS_PDK_TECHS ?= sky130,gf180mcuD,ihp-sg13g2,icsprout55
CROSS_PDK_OUT ?= $(BUILD)/pnr/cross_pdk.json
CROSS_PDK_SHELL_DIR ?= /opt/librelane
CROSS_PDK_NIX_SHELL ?= /nix/var/nix/profiles/default/bin/nix-shell
cross-pdk-pnr:
	cd $(CROSS_PDK_SHELL_DIR) && $(CROSS_PDK_NIX_SHELL) --run \
	  'cd $(CURDIR) && LIBRELANE_BIN=librelane $(PYTHON) scripts/run_cross_pdk_pnr.py \
	     --spec $(CROSS_PDK_SPEC) --techs $(CROSS_PDK_TECHS) \
	     --out $(CROSS_PDK_OUT)'

pex-jtol-sweep: magic-pex analog-macro-pex $(JTOL_PACKAGE)/rtl/serdes_rx_digital.sv
	$(PYTHON) verification/analog/pex_jtol_sweep.py \
		--package $(JTOL_PACKAGE) \
		--rate-mbps $(or $(JTOL_RATE_MBPS),100) \
		--sj-freq-mhz $(JTOL_SJ_FREQ_MHZ) \
		--frames $(or $(JTOL_FRAMES),2) \
		$(foreach a,$(JTOL_SJ_UI),--sj-ui $(a)) \
		--out $(BUILD)/verify/pex_jtol.json

rx-pex-digital-e2e: magic-pex analog-macro-pex
	$(PYTHON) verification/analog/rx_pex_digital_e2e.py \
		--package $(SOC_E2E_PACKAGE) \
		--out $(BUILD)/verify/rx_pex_digital_e2e.json

# Physical-PHY link closure: gather the LibreLane serdes_analog_link PnR run's
# DRC/LVS/STA/PEX verdicts into one hash-verified, fail-closed evidence record.
# ANALOG_PNR_RUN selects the run dir; reports UNVERIFIED if absent.
phy-link-closure:
	/usr/bin/python3 verification/analog/phy_link_closure.py \
		--run $(or $(ANALOG_PNR_RUN),build/analog_pnr_sky130/runs/analog_link_signoff) \
		--out $(or $(PHY_LINK_OUT),build/verify/phy_link_closure)

soc-e2e:
	$(PYTHON) verification/rtl/soc_runner.py --package $(SOC_E2E_PACKAGE) \
		--out $(SOC_E2E_OUT)

soc-e2e-stress:
	$(PYTHON) verification/rtl/soc_runner.py --package $(SOC_E2E_PACKAGE) \
		--rx-freq-offset-ppm 100 --tx-jitter-ps 100 --rx-jitter-ps 100 \
		--out $(SOC_E2E_STRESS_OUT)

verify-link:
	@test -n "$(VERIFY_PACKAGE)" || { \
		echo "error: verify-link requires VERIFY_PACKAGE=<generated-package>"; \
		echo "  unbound reports cannot declare link capability"; \
		exit 1; }
	$(PYTHON) scripts/verify_link.py --profile $(VERIFY_PROFILE) --out $(VERIFY_OUT) \
		$(if $(VERIFY_PACKAGE),--package $(VERIFY_PACKAGE),) \
		$(if $(VERIFY_ANALOG_LUT),--analog-lut $(VERIFY_ANALOG_LUT) --tx-load-ff $(VERIFY_TX_LOAD_FF),) \
		--jtol-min-amp-ui $(VERIFY_JTOL_MIN_AMP_UI) --jtol-amps $(VERIFY_JTOL_AMPS) \
		--ber-target $(VERIFY_BER_TARGET)

si-eye:
	$(PYTHON) -m verification.cli eye --profile verification/profiles/stressed.yaml --out $(BUILD)/verify/eye.png

si-bathtub:
	$(PYTHON) -m verification.cli bathtub --profile verification/profiles/stressed.yaml --out $(BUILD)/verify/bathtub.png --json $(BUILD)/verify/bathtub.json

si-jtol:
	$(PYTHON) -m verification.cli jtol --profile verification/profiles/stressed.yaml --out $(BUILD)/verify/jtol.json --model analytic

si-rtl-jtol:
	$(PYTHON) -m verification.rtl.runner --nbits 800 --sj-peak-ui 0.2 --sj-freq-hz 500000

regress:
	@$(PYTHON) -c "import yaml" >/dev/null 2>&1 || { \
		echo "error: $(PYTHON) cannot import PyYAML"; \
		echo "  install dependencies: $(PYTHON) -m pip install -r requirements.txt"; \
		echo "  or select a system interpreter: make regress PYTHON=/usr/bin/python3"; \
		exit 1; }
	$(PYTHON) scripts/regress.py

gen:
	SV2V=$(SV2V) $(PYTHON) scripts/gen_ip.py --spec $(SPEC) --out $(OUT) --force --ppa-db $(PPA_DB) $(GEN_FLAGS)

qualify:
	$(PYTHON) scripts/qualify.py --report $(REPORT) --level $(LEVEL)

signoff:
	$(PYTHON) scripts/collect_signoff.py --package $(PACKAGE) --reports $(REPORTS) --requested-level $(SIGNOFF_LEVEL)

ppa-import:
	$(PYTHON) scripts/import_ppa.py --csv $(PPA_CSV) --out $(PPA_OUT)

# Derive a provenance-complete measured PPA row from a completed LibreLane run.
# collect_power.py fails closed if final/metrics.json has no power__* keys.
activity-annotate:
	$(PYTHON) scripts/annotate_activity.py --liberty $(ACTIVITY_LIB) \
		--primitives $(ACTIVITY_PRIM) --out $(ACTIVITY_OUT)

# Placement-estimate CTS power.  Default activity; not energy/bit.
cts-power:
	$(PYTHON) scripts/cts_power.py --liberty $(ACTIVITY_LIB) --lef $(CTS_LEF) \
		--out $(CTS_OUT)

ppa-power-import:
	$(PYTHON) scripts/collect_power.py --run $(POWER_RUN) --out $(POWER_RECORD) \
		--csv-out $(PPA_CSV) --tech $(PPA_TECH) --scl $(PPA_SCL) \
		--kind $(PPA_KIND) --arch $(PPA_ARCH) --rate $(PPA_RATE) \
		--source $(POWER_RUN)
	$(PYTHON) scripts/import_ppa.py --csv $(PPA_CSV) --out $(PPA_OUT) --replace

clean:
	rm -rf $(BUILD) out
