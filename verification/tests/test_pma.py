import copy
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from types import SimpleNamespace
import unittest

from scripts import measure_cdr_loop as cdr_measure


ROOT = Path(__file__).resolve().parents[2]
IVERILOG = shutil.which(os.environ.get("IVERILOG", "iverilog"))
VVP = shutil.which(os.environ.get("VVP", "vvp"))
DCO = "pma/adpll_gen/pll_multiphase_dco.v"
CELLS = "tb/pll_cells_timed.v"
RX = ["rtl/cdr_parallel_top.sv", "rtl/sampler_bank.sv",
      "rtl/cdr_parallel_bbpd.sv", "rtl/cdr_decimated_loop.sv",
      "rtl/rx_parallel_gearbox.sv", "rtl/rx_parallel_align.sv",
      "rtl/receiver_sampler.sv", "pma/rx_clk8.sv"]
TX = ["rtl/tx_prbs31_macro.sv", "rtl/tx_parallel_mux.sv",
      "pma/tx_clk4.sv", "pma/tx_driver.sv"]


class TestCdrMeasurement(unittest.TestCase):
    REPORT = """Startpoint: reg_a (rising edge-triggered flip-flop clocked by clk_q)
Endpoint: reg_b (rising edge-triggered flip-flop clocked by clk_q)
Path Group: clk_q
Path Type: max
    0.125000  0.125000 ^ reg_a/Q (sg13g2_dfrbpq_1)
                2.250000 data arrival time
   -0.100000    1.900000 library setup time
                1.900000 data required time
-------------------------------------
                1.900000 data required time
               -2.250000 data arrival time
-------------------------------------
               -0.350000 slack (VIOLATED)
"""
    STATS = {"modules": {"\\measure_cdr": {
        "num_cells": 3, "area": 110.0,
        "num_cells_by_type": {"sg13g2_dfrbpq_1": 2, "sg13g2_inv_1": 1},
    }}}
    LIB = """library (sg13g2_stdcell_typ_fixture) {
    time_unit : "1ns";
    capacitive_load_unit (1, pf);
    wire_load ("Zero") { capacitance : 0.0001; }
    cell (sg13g2_dfrbpq_1) {
        area : 50.0;
        ff (IQ, IQN) { clocked_on : "CLK"; }
    }
    cell (sg13g2_inv_1) {
        area : 10.0;
    }
}
"""

    def stat(self, stats):
        return cdr_measure.parse_yosys_stat(json.dumps(stats),
                                            flop_cells={"sg13g2_dfrbpq_1"})

    def test_sta_labels_not_arbitrary_numbers(self):
        result = cdr_measure.parse_sta_report(self.REPORT + "12345.6789\n-99999.000\n")
        self.assertEqual(result["arrival_ns"], 2.25)
        self.assertEqual(result["slack_ns"], -0.35)
        self.assertEqual((result["startpoint"], result["endpoint"]), ("reg_a", "reg_b"))
        met = self.REPORT.replace("2.250000", "1.250e+0").replace("-0.350000", "0.650000").replace("VIOLATED", "MET")
        self.assertEqual(cdr_measure.parse_sta_report(met)["slack_ns"], 0.65)

    def test_sta_missing_or_ambiguous_paths(self):
        for marker in ("Startpoint:", "Endpoint:", "Path Group:", "Path Type:",
                       "slack (", "data arrival time", "data required time"):
            report = "\n".join(line for line in self.REPORT.splitlines() if marker not in line)
            with self.subTest(marker=marker), self.assertRaises(ValueError):
                cdr_measure.parse_sta_report(report)
        for text in ("", "No paths found.\n0.32\n", "Delay Time\n1.233 9.999\n", self.REPORT * 2):
            with self.subTest(text=text[:30]), self.assertRaises(ValueError):
                cdr_measure.parse_sta_report(text)

    def test_sta_inconsistent_operands_or_status(self):
        for old, new in (("Path Group: clk_q", "Path Group: clk_ph"), ("Path Type: max", "Path Type: min"),
                         ("VIOLATED", "MET"), ("-2.250000", "2.250000"),
                         ("-2.250000", "-2.250001"),
                         ("1.900000 data required time", "1.901000 data required time"),
                         ("-0.350000", "-0.351000"), ("-0.350000", "-0.350003"),
                         ("-0.350000", "-0.35")):
            with self.subTest(new=new), self.assertRaises(ValueError):
                cdr_measure.parse_sta_report(self.REPORT.replace(old, new, 1))
        for old in ("2.250000", "1.900000", "-0.350000"):
            for new in ("NaN", "inf", "-Infinity", "1e309"):
                with self.subTest(old=old, new=new), self.assertRaises(ValueError):
                    cdr_measure.parse_sta_report(self.REPORT.replace(old, new))

    def test_sta_diagnostics_fail_even_with_a_path(self):
        for error in ("Error: unknown cell", "ERROR: broken netlist",
                      "[ERROR STA-0123] missing clock", "Error STA-123: problem",
                      "Warning: library missing", "[WARNING STA-0002] partial read",
                      'invalid command name "bad"'):
            with self.subTest(error=error), self.assertRaises(ValueError):
                cdr_measure.parse_sta_report(error + "\n" + self.REPORT)

    def test_yosys_area_and_flops(self):
        result = self.stat(self.STATS)
        self.assertEqual(result["area_um2"], 110.0)
        self.assertEqual(result["mapped_cell_count"], 3)
        self.assertEqual(result["mapped_flop_count"], 2)
        for key in ("num_cells", "area", "num_cells_by_type"):
            stats = copy.deepcopy(self.STATS)
            del stats["modules"]["\\measure_cdr"][key]
            with self.subTest(key=key), self.assertRaises(ValueError):
                self.stat(stats)
        for key, value in (("area", float("nan")), ("area", float("inf")),
                           ("area", 0), ("area", -1), ("area", True),
                           ("num_cells", 4), ("num_cells", 3.0), ("num_cells", True),
                           ("num_processes", 1), ("num_memories", 1)):
            stats = copy.deepcopy(self.STATS)
            stats["modules"]["\\measure_cdr"][key] = value
            with self.subTest(key=key, value=value), self.assertRaises(ValueError):
                self.stat(stats)

    def test_yosys_unmapped_or_wrong_top(self):
        for name in ("$_DFF_P_", "other_pdk_dff", "sg13g2_inv_2"):
            stats = copy.deepcopy(self.STATS)
            cells = stats["modules"]["\\measure_cdr"]["num_cells_by_type"]
            cells[name] = cells.pop("sg13g2_dfrbpq_1")
            with self.subTest(name=name), self.assertRaises(ValueError):
                self.stat(stats)
        stats = copy.deepcopy(self.STATS)
        stats["modules"]["wrong"] = stats["modules"].pop("\\measure_cdr")
        with self.assertRaises(ValueError):
            self.stat(stats)
        stats["modules"]["measure_cdr"] = stats["modules"]["wrong"]
        with self.assertRaises(ValueError):
            self.stat(stats)
        stats = copy.deepcopy(self.STATS)
        stats["design"] = {"num_cells": 3, "area": 10.0, "num_cells_by_type": {}}
        with self.assertRaises(ValueError):
            self.stat(stats)
        for text in ("{}", "null", "[]", "1", "{}\n123", '{"modules":{},"modules":{}}'):
            with self.subTest(text=text), self.assertRaises(ValueError):
                cdr_measure.parse_yosys_stat(text, flop_cells={"sg13g2_dfrbpq_1"})

    def test_liberty_units_and_cells(self):
        lib = cdr_measure.parse_liberty(self.LIB)
        self.assertTrue(lib["cells"]["sg13g2_dfrbpq_1"]["is_flop"])
        self.assertFalse(lib["cells"]["sg13g2_inv_1"]["is_flop"])
        self.assertEqual((lib["time_unit"], lib["capacitance_unit"]), ("ns", "pF"))
        for old, new in (("sg13g2_stdcell_typ_fixture", "other_lib"), ('"1ns"', '"1ps"'),
                         ("1, pf", "1, ff"), ('"Zero"', '"Other"'),
                         ("area : 50.0", "area : NaN"), ("ff (", "ff_bank (")):
            with self.subTest(new=new), self.assertRaises(ValueError):
                cdr_measure.parse_liberty(self.LIB.replace(old, new))

    def test_constraints_keep_the_real_clock_period(self):
        args = SimpleNamespace(period_ns=2.0, input_slew_ns=0.1, output_load_pf=0.01)
        script = cdr_measure.sta_script("TT", "sg13g2_stdcell_typ_fixture", args)
        self.assertIn("create_clock -name clk_q -period 2 ", script)
        self.assertNotIn("multicycle", script)
        self.assertNotIn("false_path", script)
        for top, follow in (("cdr_decimated_loop", 0), ("cdr_decimated_loop", 1),
                            ("cdr_parallel_top", 1)):
            wrapper = cdr_measure.make_wrapper(top, follow)
            self.assertIn(".phase_init(3'b000)", wrapper)
            self.assertIn(f".CLK_FOLLOW({follow})", wrapper)
            self.assertIn(".DECIM(16)", wrapper)

    def test_tool_exit_zero_errors_and_clobber_rejected(self):
        with tempfile.TemporaryDirectory() as tmp:
            work = Path(tmp)
            runner = cdr_measure.Runner(work)
            with self.assertRaises(RuntimeError):
                runner.run([sys.executable, "-c", "raise SystemExit(7)"], work, "bad_return")
            with self.assertRaises(ValueError):
                runner.run([sys.executable, "-c", 'print("Error: fixture")'], work, "sta_fake")
            self.assertEqual(runner.commands[1]["returncode"], 0)
            self.assertTrue((work / "sta_fake.stdout.log").exists())
            with self.assertRaises(FileExistsError):
                cdr_measure.new_dir(work)


class TestPmaDependency(unittest.TestCase):
    def test_pinned_dco(self):
        manifest = json.loads((ROOT / "pma/adpll_gen/manifest.json").read_text())
        self.assertEqual(manifest["upstream_revision"], "f3ca9223c6b6f0db030b7f33119322090b93fab8")
        digest = hashlib.sha256((ROOT / DCO).read_bytes()).hexdigest()
        self.assertEqual(digest, "9bd030ad82d9e2b7fccf8e15aabf794e5f68031b2a09bcdf0f009bb8777aca23")
        self.assertEqual(digest, manifest["source"]["sha256"])
        license_path = ROOT / "pma/adpll_gen/LICENSE"
        self.assertEqual(manifest["license"]["spdx"], "Apache-2.0")
        self.assertEqual(hashlib.sha256(license_path.read_bytes()).hexdigest(),
                         manifest["license"]["sha256"])
        self.assertIn("Apache License", license_path.read_text())


class TestPmaBehavior(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        if not IVERILOG or not VVP:
            raise RuntimeError("PMA regressions require iverilog and vvp")
        cls.temp = tempfile.TemporaryDirectory(prefix="openserdes-pma-")
        cls.addClassCleanup(cls.temp.cleanup)
        cls.executables = {}

    def compile(self, top, sources, defines=(), params=None):
        params = params or {}
        key = (top, tuple(sources), tuple(defines), tuple(sorted(params.items())))
        if key not in self.executables:
            output = Path(self.temp.name) / str(len(self.executables))
            command = [IVERILOG, "-g2012", "-s", top, "-o", str(output)]
            command += [f"-D{define}" for define in defines]
            command += [f"-P{top}.{name}={value}" for name, value in params.items()]
            command += [f"tb/{top}.sv", *sources]
            result = subprocess.run(command, cwd=ROOT, text=True, capture_output=True, timeout=120)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.executables[key] = output
        return self.executables[key]

    def run_sim(self, executable, top, plusargs=(), failure=None):
        result = subprocess.run([VVP, str(executable), *plusargs], cwd=ROOT,
                                text=True, capture_output=True, timeout=120)
        output = result.stdout + result.stderr
        if failure is None:
            self.assertEqual(result.returncode, 0, output)
            self.assertIn(f"PASS: {top}", output)
        else:
            self.assertNotEqual(result.returncode, 0, output)
            self.assertIn(failure, output)
            self.assertNotIn(f"PASS: {top}", output)

    def rx_executable(self, structural, rate, long_run=False):
        defines = [f"PMA_RATE_MHZ={rate}"]
        sources = RX.copy()
        if structural:
            sources += [DCO, CELLS]
        else:
            defines += ["RX_CLK8_BEHAVIORAL"]
        return self.compile("tb_rx_parallel_pma", sources, defines,
                            {"N_CHECK": 64000 if long_run else 4000,
                             "MIN_WRAPS": 8 if long_run else 0})

    def tx_executable(self, structural, rate):
        defines = [f"PMA_RATE_MHZ={rate}"]
        sources = TX.copy()
        if structural:
            defines += ["TX_CLK4_STRUCT"]
            sources += [DCO, CELLS]
        else:
            defines += ["TX_CLK4_BEHAVIORAL"]
        return self.compile("tb_tx_prbs31_pma", sources, defines)

    def test_rx_clock_causality(self):
        top = "tb_rx_clk8_causal"
        executable = self.compile(top, ["pma/rx_clk8.sv"])
        self.run_sim(executable, top)

    def test_rx_clock_reset_and_restart(self):
        top = "tb_rx_clk8_reset"
        for structural in (False, True):
            for rate in (250, 500):
                with self.subTest(structural=structural, rate=rate):
                    defines = [f"PMA_RATE_MHZ={rate}"]
                    sources = ["pma/rx_clk8.sv", "rtl/cdr_decimated_loop.sv"]
                    if structural:
                        sources += [DCO, CELLS]
                    else:
                        defines += ["RX_CLK8_BEHAVIORAL"]
                    self.run_sim(self.compile(top, sources, defines), top)

    def test_loop_drought_and_reacquisition(self):
        top = "tb_cdr_decimated_loop"
        for follow in (0, 1):
            for decim in (4, 16):
                for leak_bits, stale_bits, lock_edges in (
                        (6, 6, 3), (0, 0, 3), (-1, 6, 3),
                        (5, 6, 3), (6, 5, 3), (6, 6, 0), (6, 6, 1)):
                    with self.subTest(follow=follow, decim=decim,
                                      leak_bits=leak_bits, stale_bits=stale_bits,
                                      lock_edges=lock_edges):
                        executable = self.compile(top, ["rtl/cdr_decimated_loop.sv"], params={
                            "CLK_FOLLOW": follow, "DECIM": decim, "LOCK_EDGES": lock_edges,
                            "LEAK_UI_BITS": leak_bits, "LOCK_STALE_BITS": stale_bits})
                        self.run_sim(executable, top)

    def test_loop_frequency_parameters(self):
        top = "tb_cdr_decimated_loop"
        for follow in (0, 1):
            for decim in (4, 16):
                for frac, ki, probe in (
                        (1, 1, 12), (3, 1, 4), (4, 3, 12), (6, 1, 3),
                        (8, 0, 12), (8, -3, 12), (8, 17, 16),
                        (8, 2047, 12), (8, 2048, 12), (8, 4097, 12),
                        (10, 3, 16)):
                    with self.subTest(follow=follow, decim=decim, frac=frac,
                                      ki=ki, probe=probe):
                        executable = self.compile(top, ["rtl/cdr_decimated_loop.sv"], params={
                            "CLK_FOLLOW": follow, "DECIM": decim,
                            "FREQ_FRAC": frac, "KI": ki, "FRAC_BITS": probe})
                        self.run_sim(executable, top)

    def test_tx_data_and_clock_control(self):
        for structural in (False, True):
            for rate in (250, 500):
                with self.subTest(structural=structural, rate=rate):
                    self.run_sim(self.tx_executable(structural, rate), "tb_tx_prbs31_pma")

    def test_rx_patterns_and_offsets(self):
        for structural in (False, True):
            for rate in (250, 500):
                executable = self.rx_executable(structural, rate)
                for pattern in range(4):
                    for ppm in (-1000, 0, 1000):
                        with self.subTest(structural=structural, rate=rate, pattern=pattern, ppm=ppm):
                            self.run_sim(executable, "tb_rx_parallel_pma",
                                         [f"+PATTERN={pattern}", f"+PPM={ppm}"])
                for phase in (1, 3, 7):
                    with self.subTest(structural=structural, rate=rate, phase=phase):
                        self.run_sim(executable, "tb_rx_parallel_pma", [f"+PH_OFF={phase}"])

    def test_rx_multiple_full_phase_wraps(self):
        for structural in (False, True):
            for rate in (250, 500):
                executable = self.rx_executable(structural, rate, long_run=True)
                for ppm in (-1000, 1000):
                    with self.subTest(structural=structural, rate=rate, ppm=ppm):
                        self.run_sim(executable, "tb_rx_parallel_pma", [f"+PPM={ppm}"])

    def test_loop_phase_checker_fails_closed(self):
        top = "tb_cdr_decimated_loop"
        for follow in (0, 1):
            with self.subTest(follow=follow):
                executable = self.compile(top, ["rtl/cdr_decimated_loop.sv"],
                                          params={"CLK_FOLLOW": follow})
                self.run_sim(executable, top, ["+INJECT_PHASE_ERROR"],
                             failure="phase/slip mismatch")

    def test_checkers_fail_closed(self):
        top = "tb_rx_clk8_causal"
        self.run_sim(self.compile(top, ["pma/rx_clk8.sv"]), top,
                     ["+INJECT_LATE_EDGE"], failure="Clock rise after the certified reference horizon")
        for structural in (False, True):
            for fault in ("INJECT_ERROR", "INJECT_X"):
                with self.subTest(structural=structural, fault=f"rx_{fault}"):
                    self.run_sim(self.rx_executable(structural, 500), "tb_rx_parallel_pma",
                                 [f"+{fault}"], failure="RX stream mismatch")
                with self.subTest(structural=structural, fault=f"tx_{fault}"):
                    self.run_sim(self.tx_executable(structural, 500), "tb_tx_prbs31_pma",
                                 [f"+{fault}"], failure="TX_PMA_DATA")
            with self.subTest(structural=structural, fault="rx_timeout"):
                self.run_sim(self.rx_executable(structural, 500), "tb_rx_parallel_pma",
                             ["+FORCE_TIMEOUT"], failure="RX watchdog timeout")
            with self.subTest(structural=structural, fault="tx_timeout"):
                self.run_sim(self.tx_executable(structural, 500), "tb_tx_prbs31_pma",
                             ["+FORCE_TIMEOUT"], failure="TX_PMA_WATCHDOG")


if __name__ == "__main__":
    unittest.main()
