#!/usr/bin/env python3
"""Compare baseline/current SG13G2 mapped area and clk_q setup paths; not physical signoff."""

from __future__ import annotations

import argparse
from collections.abc import Collection
from datetime import datetime, timezone
import hashlib
import json
import math
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
BASELINE = "9ad99a2"
LOOP = "rtl/cdr_decimated_loop.sv"
WRAPPER_TOP = "measure_cdr"
DEPENDENCIES = (
    "cdr_parallel_top.sv", "sampler_bank.sv", "receiver_sampler.sv",
    "cdr_parallel_bbpd.sv", "rx_parallel_gearbox.sv", "rx_parallel_align.sv",
)
NUMBER = r"[+-]?(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?"


def check_tool_log(text: str, tool: str = "tool") -> None:
    """Reject tool errors, including exit-zero OpenSTA diagnostics and warnings."""
    for line in text.splitlines():
        if (re.match(r"\s*(?:\[\s*)?(?:error|fatal)\b", line, re.I)
                or re.search(r"(?:^|\s)(?:error|fatal)(?:\s*[:\[]|\s+\d+\s*:|\s*$)", line, re.I)):
            raise ValueError(f"{tool} diagnostic: {line.strip()}")
        if re.search(r"invalid command name|can't read .*no such variable|"
                     r"couldn't read file|\bsyntax error\b|\bwhile executing\b", line, re.I):
            raise ValueError(f"{tool} diagnostic: {line.strip()}")
        if tool.lower() in ("sta", "opensta") and re.match(r"\s*(?:\[\s*)?warning\b", line, re.I):
            raise ValueError(f"{tool} warning (not ignored): {line.strip()}")


def _one(pattern: str, text: str, label: str) -> str:
    matches = re.findall(pattern, text, re.M)
    if len(matches) != 1:
        raise ValueError(f"expected exactly one {label}, found {len(matches)}")
    return matches[0]


def _finite(value: object, label: str) -> float:
    if isinstance(value, bool) or not isinstance(value, (int, float, str)):
        raise ValueError(f"invalid {label}: {value!r}")
    try:
        result = float(value)
    except (ValueError, OverflowError) as exc:
        raise ValueError(f"invalid {label}: {value!r}") from exc
    if not math.isfinite(result):
        raise ValueError(f"nonfinite {label}")
    return result


def parse_sta_report(text: str) -> dict:
    """Parse one complete clk_q max path in ns, checking duplicate operands and slack."""
    check_tool_log(text, "OpenSTA")
    start = _one(r"^\s*Startpoint:\s*(\S+)(?:[^\n]*)$", text, "Startpoint")
    end = _one(r"^\s*Endpoint:\s*(\S+)(?:[^\n]*)$", text, "Endpoint")
    group = _one(r"^\s*Path Group:\s*(\S+)\s*$", text, "Path Group")
    kind = _one(r"^\s*Path Type:\s*(\S+)\s*$", text, "Path Type")
    if group != "clk_q" or kind != "max":
        raise ValueError(f"expected clk_q max path, got {group} {kind}")
    def time_rows(label: str) -> list[str]:
        rows = re.findall(rf"^[^\n]*\b{label}\s*$", text, re.M)
        values = []
        for row in rows:
            match = re.fullmatch(rf"\s*({NUMBER})\s+{label}\s*", row)
            if not match:
                raise ValueError(f"malformed {label} row: {row!r}")
            values.append(match[1])
        return values

    arrivals = time_rows("data arrival time")
    required = time_rows("data required time")
    # A full report contains the forward arrival and its negated slack operand.
    if len(arrivals) != 2 or len(required) not in (1, 2):
        raise ValueError("expected full report arrival/required-time rows")
    arrival = _finite(arrivals[0], "arrival")
    req = _finite(required[0], "required")
    if arrival != -_finite(arrivals[1], "negated arrival"):
        raise ValueError("inconsistent duplicated data arrival time")
    if any(req != _finite(v, "required") for v in required):
        raise ValueError("inconsistent duplicated data required time")
    slack_text = _one(rf"^\s*({NUMBER})\s+slack\s+\((?:MET|VIOLATED)\)\s*$", text, "slack")
    slack = _finite(slack_text, "slack")
    status = _one(rf"^\s*{NUMBER}\s+slack\s+\((MET|VIOLATED)\)\s*$", text, "slack status")

    def resolution(token: str) -> float:
        mantissa, _, exponent = token.lower().partition("e")
        decimals = len(mantissa.partition(".")[2])
        power = int(exponent or "0") - decimals
        if power > -3 or power < -300:
            raise ValueError("STA report must have finite >=3-digit time precision")
        return 10.0 ** power

    # Each of the three operands may have independent print-rounding error.
    tolerance = sum(resolution(v) for v in (arrivals[0], required[0], slack_text)) / 2 + 1e-12
    if abs(req - arrival - slack) > tolerance:
        raise ValueError("slack is inconsistent with required minus arrival")
    if (status == "MET" and slack < 0) or (status == "VIOLATED" and slack > 0):
        raise ValueError("slack sign disagrees with MET/VIOLATED")
    return {"startpoint": start, "endpoint": end, "path_group": group,
            "path_type": kind, "arrival_ns": arrival, "required_ns": req,
            "slack_ns": slack, "slack_status": status}


def _unique_object(pairs: list) -> dict:
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError(f"duplicate JSON key: {key}")
        result[key] = value
    return result


def parse_yosys_stat(text: str, *, flop_cells: Collection[str],
                     top: str = WRAPPER_TOP) -> dict:
    """Parse isolated Yosys stat JSON; flop_cells must come from native Liberty ff groups."""
    check_tool_log(text, "Yosys")
    def reject_constant(value: str) -> None:
        raise ValueError(f"nonfinite JSON constant: {value}")

    data = json.loads(text, object_pairs_hook=_unique_object, parse_constant=reject_constant)
    if not isinstance(data, dict) or not isinstance(data.get("modules"), dict):
        raise ValueError("missing Yosys modules")
    modules = data["modules"]
    if len(modules) != 1 or next(iter(modules)).lstrip("\\") != top:
        raise ValueError("expected exactly the flattened measurement top in stat")
    module = next(iter(modules.values()))
    if not isinstance(module, dict):
        raise ValueError("invalid Yosys module statistics")
    area = _finite(module.get("area"), "mapped cell area")
    cells = module.get("num_cells_by_type")
    count = module.get("num_cells")
    if area <= 0 or type(count) is not int or count <= 0 or not isinstance(cells, dict) or not cells:
        raise ValueError("missing/invalid mapped area or cell counts")
    if any(not re.fullmatch(r"sg13g2_[A-Za-z0-9_]+", name)
           or type(n) is not int or n <= 0 for name, n in cells.items()):
        raise ValueError("unmapped/non-native cell or invalid cell count")
    if sum(cells.values()) != count:
        raise ValueError("mapped cell counts do not add up")
    if module.get("num_processes", 0) != 0 or module.get("num_memories", 0) != 0:
        raise ValueError("unmapped processes or memories remain")
    if "design" in data:
        design = data["design"]
        if (not isinstance(design, dict) or design.get("num_cells") != count
                or design.get("num_cells_by_type") != cells
                or _finite(design.get("area"), "design area") != area):
            raise ValueError("design totals disagree with flattened module statistics")
    flops = sum(n for name, n in cells.items() if name in flop_cells)
    if flops <= 0:
        raise ValueError("no mapped Liberty flip-flops found")
    return {"area_um2": area, "mapped_cell_count": count,
            "mapped_flop_count": flops, "cells_by_type": cells}


def parse_liberty(text: str) -> dict:
    """Read native SG13G2 units, areas and flop types; Yosys/OpenSTA validate timing arcs."""
    text = re.sub(r"/\*.*?\*/|//[^\n]*", "", text, flags=re.S)
    name = _one(r'^\s*library\s*\(\s*"?(sg13g2_stdcell_[\w]+)"?\s*\)\s*\{', text, "native library")
    time_unit = _one(r'^\s*time_unit\s*:\s*"([^"]+)"\s*;', text, "time unit")
    cap = _one(r'^\s*capacitive_load_unit\s*\(\s*([^\n)]+)\)\s*;', text, "capacitance unit")
    if time_unit != "1ns" or re.sub(r'\s|"', '', cap).lower() != "1,pf":
        raise ValueError("only native 1ns / 1pF Liberty units are supported")
    if not re.search(r'\bwire_load\s*\(\s*"?Zero"?\s*\)\s*\{', text):
        raise ValueError("native Zero wire-load model is required")
    starts = list(re.finditer(r'^\s*cell\s*\(\s*"?([\w]+)"?\s*\)\s*\{', text, re.M))
    cells = {}
    for i, match in enumerate(starts):
        cell = match[1]
        if not cell.startswith("sg13g2_") or cell in cells:
            raise ValueError(f"non-native/duplicate Liberty cell: {cell}")
        body = text[match.end():starts[i + 1].start() if i + 1 < len(starts) else len(text)]
        area = _finite(_one(rf'^\s*area\s*:\s*({NUMBER})\s*;', body, f"{cell} area"), "cell area")
        if area <= 0 or re.search(r"\bff_bank\s*\(", body):
            raise ValueError(f"unsupported cell area or multi-bit flop: {cell}")
        cells[cell] = {"area_um2": area, "is_flop": bool(re.search(r"\bff\s*\(", body)),
                       "is_latch": bool(re.search(r"\blatch\s*\(", body))}
    if not cells or not any(c["is_flop"] for c in cells.values()):
        raise ValueError("missing Liberty cells/flip-flops")
    return {"name": name, "time_unit": "ns", "capacitance_unit": "pF", "cells": cells}


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def snapshot(path: Path) -> bytes:
    """Reject files observed changing during a read; never reread for synthesis."""
    with path.open("rb") as stream:
        before = os.fstat(stream.fileno())
        data = stream.read()
        after = os.fstat(stream.fileno())
    current = path.stat()
    identity = lambda s: (s.st_dev, s.st_ino, s.st_size, s.st_mtime_ns, s.st_ctime_ns)
    if identity(before) != identity(after) or identity(after) != identity(current):
        raise RuntimeError(f"source changed while snapshotting: {path}; run again in a new directory")
    return data


def new_dir(path: Path) -> None:
    if not path.parent.is_dir():
        raise ValueError(f"parent directory must already exist: {path.parent}")
    path.mkdir()  # Deliberately no exist_ok: even an empty output is not reusable.


def make_wrapper(top: str, clk_follow: int) -> str:
    common = ["clk_q", "rst_n", "enable", "pi_code", "pi_frac", "lock", "lock_stale",
              "slip_evt", "slip_drop", "slip_insert", "freq_trim"]
    if top == "cdr_decimated_loop":
        extra_ports = "input wire signed [3:0] vote, input wire vote_valid,\n    output wire [2:0] slip_pi,"
        extra_names = ["vote", "vote_valid", "slip_pi"]
        parameters = f".CLK_FOLLOW({clk_follow})"
    else:
        extra_ports = "input wire [7:0] clk_ph, input wire data_in,\n    output wire [15:0] rx_word, output wire word_valid,"
        extra_names = ["clk_ph", "data_in", "rx_word", "word_valid"]
        parameters = ".CLK_FOLLOW(1), .ROT_EN(0), .DATA_W(16)"
    connections = ",\n        ".join(f".{p}({p})" for p in common + extra_names)
    return f"""`default_nettype none
module {WRAPPER_TOP} (
    input wire clk_q, input wire rst_n, input wire enable,
    {extra_ports}
    output wire [2:0] pi_code, output wire [7:0] pi_frac,
    output wire lock, output wire lock_stale, output wire slip_evt,
    output wire [1:0] slip_drop, output wire [1:0] slip_insert,
    output wire signed [12:0] freq_trim
);
    {top} #(.PH_W(3), .FREQ_FRAC(8), .DECIM(16), .FRAC_BITS(12),
        .KI(1), .KP_SHIFT(5), .LEAK_UI_BITS(12), .LOCK_EDGES(16),
        .LOCK_STALE_BITS(16), {parameters}) dut (
        .phase_init(3'b000),
        {connections}
    );
endmodule
"""


class Runner:
    def __init__(self, output: Path):
        self.output = output
        self.commands: list[dict] = []
        self.env = dict(os.environ, LC_ALL="C", TZ="UTC", TMPDIR=str(output / "tmp"),
                        TMP=str(output / "tmp"), TEMP=str(output / "tmp"), HOME=str(output / "tmp"))

    def run(self, argv: list[str], cwd: Path, label: str) -> str:
        log_dir = cwd if cwd.is_relative_to(self.output) else self.output
        record = {"argv": argv, "cwd": str(cwd), "stdout": str(log_dir / f"{label}.stdout.log"),
                  "stderr": str(log_dir / f"{label}.stderr.log")}
        self.commands.append(record)
        proc = subprocess.run(argv, cwd=cwd, env=self.env, capture_output=True)
        Path(record["stdout"]).write_bytes(proc.stdout)
        Path(record["stderr"]).write_bytes(proc.stderr)
        record["returncode"] = proc.returncode
        if proc.returncode:
            raise RuntimeError(f"{label} exited {proc.returncode}; see {record['stderr']} and {record['stdout']}")
        stdout = proc.stdout.decode("utf-8")
        check_tool_log(stdout + "\n" + proc.stderr.decode("utf-8"), "OpenSTA" if label.startswith("sta_") else label)
        return stdout


def sta_script(corner: str, lib_name: str, args: argparse.Namespace) -> str:
    # Controlled relative paths keep user-supplied library names out of Tcl.
    return f"""read_liberty ../inputs/{corner}.lib
read_verilog mapped.v
link_design {WRAPPER_TOP}
set_units -time ns -capacitance pF
create_clock -name clk_q -period {args.period_ns:.12g} [get_ports clk_q]
set_clock_transition {args.input_slew_ns:.12g} [get_clocks clk_q]
set_input_transition {args.input_slew_ns:.12g} [all_inputs]
set_load {args.output_load_pf:.12g} [all_outputs]
set_wire_load_mode top
set_wire_load_model -name Zero -library {lib_name}
puts CDR_PATH_BEGIN
report_checks -from [get_clocks clk_q] -to [get_clocks clk_q] -path_delay max -group_count 1 -endpoint_count 1 -format full_clock_expanded -digits 6
puts CDR_PATH_END
puts CDR_STA_DONE
exit
"""


def measure(args: argparse.Namespace, output: Path, runner: Runner, tools: dict) -> dict:
    # Snapshot EVERY source and library before invoking any synthesis/STA tool.
    commit = runner.run(["git", "rev-parse", f"{BASELINE}^{{commit}}"], ROOT, "baseline_commit").strip()
    baseline = runner.run(["git", "show", f"{BASELINE}:{LOOP}"], ROOT, "baseline_source").encode("utf-8")
    candidate = snapshot(ROOT / LOOP)
    shared = {name: snapshot(ROOT / "rtl" / name) for name in DEPENDENCIES} if args.top == "cdr_parallel_top" else {}
    libraries = {name: snapshot(path) for name, path in args.libraries.items()}
    metadata = {name: parse_liberty(data.decode("utf-8")) for name, data in libraries.items()}
    if not metadata["TT"]["name"].startswith("sg13g2_stdcell_typ_"):
        raise ValueError("--liberty must be a native SG13G2 TT (typ) library")
    wrapper = make_wrapper(args.top, args.clk_follow).encode("utf-8")
    sources = {}
    for name, data in shared.items():
        (output / "inputs" / name).write_bytes(data)
        sources[f"rtl/{name}"] = {"sha256": sha256(data), "snapshot": f"inputs/{name}"}
    (output / "inputs" / "wrapper.sv").write_bytes(wrapper)
    helper = snapshot(Path(__file__).resolve())
    (output / "inputs" / "measure_cdr_loop.py").write_bytes(helper)
    for name, data in libraries.items():
        (output / "inputs" / f"{name}.lib").write_bytes(data)
    for name, data in (("baseline", baseline), ("candidate", candidate)):
        new_dir(output / name)
        (output / name / "loop.sv").write_bytes(data)
    manifest = {
        "schema_version": 1, "snapshot_utc": datetime.now(timezone.utc).isoformat(),
        "baseline_commit": commit, "baseline_source": f"{BASELINE}:{LOOP}",
        "candidate_source": str(ROOT / LOOP),
        "loop_sha256": {"baseline": sha256(baseline), "candidate": sha256(candidate)},
        "shared_sources": sources, "wrapper_sha256": sha256(wrapper), "helper_sha256": sha256(helper),
        "libraries": {name: {"original_path": str(args.libraries[name]), "snapshot": f"inputs/{name}.lib",
                              "sha256": sha256(data), "library_name": metadata[name]["name"]}
                      for name, data in libraries.items()},
    }
    (output / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
    versions = {}
    for tool, flag in (("sv2v", "--version"), ("yosys", "-V"), ("sta", "-version")):
        version = runner.run([tools[tool], flag], output, f"version_{tool}").strip()
        if not version:
            raise ValueError(f"missing {tool} version")
        versions[tool] = {"path": tools[tool], "version": version}
    versions["abc"] = {"path": tools["yosys-abc"], "version": runner.run(
        [tools["yosys-abc"], "-c", "version"], output, "version_abc").strip()}
    if not versions["abc"]["version"]:
        raise ValueError("missing ABC version")
    mapping = metadata["TT"]["cells"]
    flops = {name for name, cell in mapping.items() if cell["is_flop"]}
    measurements = {}
    for variant in ("baseline", "candidate"):
        work = output / variant
        converted = runner.run([tools["sv2v"], "loop.sv"] + [f"../inputs/{name}" for name in shared]
                               + ["../inputs/wrapper.sv"], work, "sv2v")
        if not converted.strip():
            raise ValueError("sv2v produced no Verilog")
        (work / "converted.v").write_text(converted)
        # Yosys embeds the ABC executable path in a shell command.
        abc = tools["yosys-abc"]
        if not re.fullmatch(r"[/A-Za-z0-9_.+-]+", abc):
            raise ValueError("ABC executable path contains unsupported shell characters")
        (work / "synth.ys").write_text(f"""read_liberty -lib ../inputs/TT.lib
read_verilog converted.v
hierarchy -check -top {WRAPPER_TOP}
flatten
delete t:$scopeinfo
synth -top {WRAPPER_TOP} -noabc
dfflibmap -liberty ../inputs/TT.lib
abc -exe {abc} -liberty ../inputs/TT.lib
opt_clean
check -mapped -assert
write_verilog -noattr -noexpr -simple-lhs mapped.v
tee -o stat.json stat -top {WRAPPER_TOP} -liberty ../inputs/TT.lib -json
""")
        runner.run([tools["yosys"], "-T", "-s", "synth.ys"], work, "yosys")
        statistics = parse_yosys_stat((work / "stat.json").read_text(), flop_cells=flops)
        used = statistics["cells_by_type"]
        if set(used) - mapping.keys() or any(mapping[name]["is_latch"] for name in used):
            raise ValueError("unknown mapped cells or unexpected latches")
        area = sum(mapping[name]["area_um2"] * n for name, n in used.items())
        if not math.isclose(area, statistics["area_um2"], rel_tol=1e-6, abs_tol=1e-5):
            raise ValueError("Yosys area disagrees with sum of mapped Liberty cell areas")
        netlist_hash = sha256((work / "mapped.v").read_bytes())
        corners = {}
        for corner, lib in metadata.items():
            if set(used) - lib["cells"].keys():
                raise ValueError(f"{corner} library lacks cells in TT-mapped netlist")
            tcl = f"sta_{corner}.tcl"
            (work / tcl).write_text(sta_script(corner, lib["name"], args))
            log = runner.run([tools["sta"], "-no_init", "-exit", tcl], work, f"sta_{corner}")
            if log.splitlines().count("CDR_STA_DONE") != 1:
                raise ValueError(f"{corner}: OpenSTA did not finish the script")
            report = _one(r"(?s)^CDR_PATH_BEGIN\n(.*?)^CDR_PATH_END$", log, "delimited STA report")
            path = parse_sta_report(report)
            path["mapped_netlist_sha256"] = netlist_hash
            corners[corner] = path
        measurements[variant] = dict(statistics, corners=corners, mapped_netlist_sha256=netlist_hash)
    # Later live-file changes do not invalidate measurements of the snapshot.
    try:
        current_hash = sha256(snapshot(ROOT / LOOP))
        observation_error = None
    except (OSError, RuntimeError) as exc:
        current_hash = None
        observation_error = str(exc)
    changed = current_hash != manifest["loop_sha256"]["candidate"]
    return {
        "schema_version": 1, "status": "complete", "manifest": manifest,
        "tools": versions, "top": args.top, "wrapper_top": WRAPPER_TOP,
        "parameters": {"CLK_FOLLOW": args.clk_follow, "DECIM": 16, "FREQ_FRAC": 8,
                       "PH_W": 3, "FRAC_BITS": 12, "KI": 1, "KP_SHIFT": 5,
                       "LEAK_UI_BITS": 12, "LOCK_EDGES": 16, "LOCK_STALE_BITS": 16,
                       "phase_init": 0, **({"ROT_EN": 0, "DATA_W": 16} if shared else {})},
        "units": {"time": "ns", "capacitance": "pF", "area": "um^2 (native Liberty cell area sum)"},
        "constraints": {"period_ns": args.period_ns, "input_slew_ns": args.input_slew_ns,
                        "clock_slew_ns": args.input_slew_ns, "output_load_pf": args.output_load_pf,
                        "mapping_corner": "TT", "wire_load_model": "native Zero (tiny nonzero RC)",
                        "clock_latency_ns": 0, "clock_uncertainty_ns": 0,
                        "input_delays": None, "output_delays": None,
                        "case_analysis": [], "false_paths": [], "multicycle_paths": []},
        "scope": {
            "timed": "Worst max/setup clk_q register-to-register path, one period, ideal 50% clock; no DECIM relaxation.",
            "untimed": "All input-to-register, register-to-output and input-to-output interfaces; external reset recovery/removal and enable arrivals; clk_ph sampler and crossing paths in RX top.",
            "synthesis": "phase_init tied to zero before synthesis for constant asynchronous resets; rst_n and enable remain ports, not constants. All wrapper outputs retained. TT area mapping with default ABC script, no ABC delay target; slew/load apply in STA only.",
            "limitations": "Cell-level pre-route estimate with native Zero WLM, no CTS/extracted parasitics, hold analysis, power, equivalence or signoff. RX top includes behavioral digital sampler flops, not an analog receiver macro.",
        },
        "candidate_changed_after_snapshot": changed,
        "candidate_after_run_sha256": current_hash,
        "candidate_observation_error": observation_error,
        "comparison_note": "Only snapshotted sources are measured. No optimization gain is inferred; establish candidate intent/equivalence separately.",
        "measurements": measurements,
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--liberty", type=Path, required=True, help="Native TT Liberty used for mapping and TT STA")
    parser.add_argument("--corner", action="append", default=[], metavar="NAME=PATH", help="Additional native Liberty for same-netlist STA; repeatable")
    parser.add_argument("--output", type=Path, required=True, help="New artifact directory; parent must exist; refuses clobbering")
    parser.add_argument("--top", choices=("cdr_decimated_loop", "cdr_parallel_top"), default="cdr_decimated_loop")
    parser.add_argument("--clk-follow", type=int, choices=(0, 1), default=1, help="Loop parameter; RX top requires 1 (ROT_EN=0)")
    parser.add_argument("--period-ns", type=float, default=2.0)
    parser.add_argument("--input-slew-ns", type=float, default=0.1, help="Input and ideal-clock transition time in ns (default 0.1)")
    parser.add_argument("--output-load-pf", type=float, default=0.01, help="Load on each output in pF (default 0.01 = 10 fF)")
    args = parser.parse_args(argv)
    try:
        for key in ("period_ns", "input_slew_ns", "output_load_pf"):
            value = _finite(getattr(args, key), key)
            if value < 0 or (key == "period_ns" and value == 0):
                raise ValueError(f"invalid {key}: {value}")
        if args.top == "cdr_parallel_top" and args.clk_follow != 1:
            raise ValueError("cdr_parallel_top comparison requires --clk-follow 1 and fixes ROT_EN=0")
        args.libraries = {"TT": args.liberty.expanduser().resolve(strict=True)}
        for corner in args.corner:
            name, separator, path = corner.partition("=")
            name = name.upper()
            if not separator or not path or not re.fullmatch(r"[A-Z][A-Z0-9_-]*", name):
                raise ValueError(f"invalid --corner {corner!r}; expected NAME=PATH")
            resolved = Path(path).expanduser().resolve(strict=True)
            if name in args.libraries:
                if name == "TT" and resolved == args.libraries["TT"]:
                    continue
                raise ValueError(f"duplicate corner: {name}; TT must match --liberty")
            args.libraries[name] = resolved
        tools = {}
        for tool in ("sv2v", "yosys", "sta", "yosys-abc"):
            found = shutil.which(tool)
            if found is None:
                raise ValueError(f"required tool not found: {tool}")
            tools[tool] = str(Path(found).absolute())
        requested = args.output.expanduser().absolute()
        if requested.exists() or requested.is_symlink():
            raise ValueError(f"refusing to clobber existing output: {requested}")
        output = requested.resolve()
        if not re.fullmatch(r"/[A-Za-z0-9_./+-]+", str(output)):
            raise ValueError("--output absolute path must contain only letters/digits, /, _, ., + and - (Yosys/ABC scratch-path limitation)")
        new_dir(output)
    except (OSError, ValueError) as exc:
        parser.exit(2, f"error: {exc}\n")
    runner = Runner(output)
    try:
        new_dir(output / "tmp")
        new_dir(output / "inputs")
        results = measure(args, output, runner, tools)
        (output / "results.json").write_text(json.dumps(results, indent=2, allow_nan=False) + "\n")
    except (OSError, RuntimeError, ValueError, subprocess.SubprocessError) as exc:
        (output / "failure.json").write_text(json.dumps({"status": "failed", "error": str(exc)}, indent=2) + "\n")
        print(f"error: {exc}; artifacts retained in {output}", file=sys.stderr)
        return 1
    finally:
        (output / "commands.json").write_text(json.dumps(runner.commands, indent=2) + "\n")
    print(f"Wrote {output / 'results.json'} (pre-route characterization only)")
    if results["candidate_changed_after_snapshot"]:
        print("Working-tree candidate changed after snapshot; results describe only the recorded source hash.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
