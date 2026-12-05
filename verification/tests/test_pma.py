import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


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
