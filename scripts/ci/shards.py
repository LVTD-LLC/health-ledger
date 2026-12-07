#!/usr/bin/env python3
"""Splits the Rust test suite across CI shards without losing a test target.

    shards.py plan            print which shard runs what
    shards.py check           fail unless the plan covers every target exactly once
    shards.py run <shard>     run one shard (1-based) and check that it ran its share

The suite is cut into units that `cargo test --workspace` can select without
changing what is compiled: all library unit tests (`--lib`), binary unit tests
(`--bins`), doc tests (`--doc`) and each integration test file (`--test name`).
Every unit still runs under `--workspace`, so Cargo features are unified
exactly as in an unsharded run; `-p <crate>` would drop feature-gated tests.

The plan is a pure function of the repository: the targets come from
`cargo metadata`, the weights from test-times.json next to this file. Every
shard therefore computes the same plan, `check` proves the plan is complete
before anything runs, and each shard proves it ran its own share. A target
with no recorded time is still planned (with a default weight), so forgetting
to record a time costs balance, never coverage.
"""

import json
import os
import re
import subprocess
import sys
import time
from pathlib import Path

SHARDS = 3
DEFAULT_SECONDS = 5.0
ROOT = Path(__file__).resolve().parents[2]
TIMES = Path(__file__).with_name("test-times.json")


def targets():
    """Every unit `cargo test --workspace` runs, from Cargo's own metadata."""
    out = subprocess.run(
        ["cargo", "metadata", "--no-deps", "--format-version", "1", "--locked"],
        cwd=ROOT, check=True, capture_output=True, text=True,
    ).stdout
    units = set()
    for package in json.loads(out)["packages"]:
        for target in package["targets"]:
            kinds = set(target["kind"])
            if target["doctest"]:
                units.add("doc")
            if not target["test"]:
                continue
            if kinds & {"lib", "rlib", "proc-macro", "cdylib", "staticlib", "dylib"}:
                units.add("lib")
            elif "bin" in kinds:
                units.add("bins")
            elif "test" in kinds:
                units.add("test:" + target["name"])
            else:
                # A new kind of tested target: refuse to guess where it runs.
                sys.exit(f"shards.py does not know how to run {package['name']} target {target['name']} ({kinds})")
    return sorted(units)


def plan():
    times = json.loads(TIMES.read_text())
    units = targets()
    shards = [[] for _ in range(SHARDS)]
    load = [0.0] * SHARDS
    # Longest first into the emptiest shard; ties broken by name and index, so it is deterministic.
    for unit in sorted(units, key=lambda u: (-times.get(u, DEFAULT_SECONDS), u)):
        i = min(range(SHARDS), key=lambda n: (load[n], n))
        shards[i].append(unit)
        load[i] += times.get(unit, DEFAULT_SECONDS)
    return units, shards, load, times


def check():
    units, shards, load, times = plan()
    planned = [u for shard in shards for u in shard]
    missing = sorted(set(units) - set(planned))
    twice = sorted({u for u in planned if planned.count(u) > 1})
    extra = sorted(set(planned) - set(units))
    for i, shard in enumerate(shards):
        print(f"shard {i + 1}: {load[i]:5.1f}s  {' '.join(sorted(shard))}")
    for unit in sorted(set(units) - set(times)):
        print(f"::warning title=No recorded time::{unit} is planned with the default {DEFAULT_SECONDS}s; add it to scripts/ci/test-times.json")
    if missing or twice or extra:
        sys.exit(f"shard plan is wrong: missing {missing}, planned twice {twice}, unknown {extra}")
    print(f"{len(units)} test targets, each in exactly one of {SHARDS} shards")


def cargo_args(units):
    args = []
    for unit in sorted(units):
        if unit == "lib":
            args.append("--lib")
        elif unit == "bins":
            args.append("--bins")
        elif unit.startswith("test:"):
            args += ["--test", unit[5:]]
    return args


RUNNING = re.compile(r"^\s*Running (unittests )?(\S+)")
DOC = re.compile(r"^\s*Doc-tests ")
RESULT = re.compile(r"^test result: \w+\. (\d+) passed; (\d+) failed; .* finished in ([\d.]+)s")


def unit_of(match):
    path = match.group(2)
    if not match.group(1):
        return "test:" + Path(path).stem
    return "bins" if path.endswith("main.rs") else "lib"


def cargo_test(args, ran):
    """Runs one `cargo test`, echoing its output, and records what actually ran."""
    command = ["cargo", "test", "--locked", "--workspace", *args]
    print("+ " + " ".join(command), flush=True)
    process = subprocess.Popen(command, cwd=ROOT, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    current = None
    for line in process.stdout:
        sys.stdout.write(line)
        plain = re.sub(r"\x1b\[[0-9;]*m", "", line)
        if m := RUNNING.match(plain):
            current = unit_of(m)
        elif DOC.match(plain):
            current = "doc"
        elif (m := RESULT.match(plain)) and current:
            entry = ran.setdefault(current, {"tests": 0, "seconds": 0.0})
            entry["tests"] += int(m.group(1)) + int(m.group(2))
            entry["seconds"] += float(m.group(3))
    return process.wait()


def run(shard):
    units, shards, _, times = plan()
    mine = set(shards[shard - 1])
    print(f"shard {shard}/{SHARDS}: {' '.join(sorted(mine))}", flush=True)
    ran, status, started = {}, 0, time.time()
    args = cargo_args(mine)
    if args:
        status |= cargo_test(args, ran)
    if "doc" in mine:
        status |= cargo_test(["--doc"], ran)

    print()
    for unit in sorted(ran):
        print(f"{ran[unit]['seconds']:6.1f}s  {ran[unit]['tests']:4d} tests  {unit}  (recorded {times.get(unit, '-')}s)")
    print(f"shard wall time {time.time() - started:.0f}s including compilation")
    Path(os.environ.get("RUNNER_TEMP", "/tmp"), f"test-times-{shard}.json").write_text(
        json.dumps({unit: round(ran[unit]["seconds"], 1) for unit in sorted(ran)}, indent=2) + "\n"
    )
    if status:
        sys.exit(status)
    # Cargo prints nothing for doc tests when no library has any to build.
    not_run = sorted(mine - set(ran) - {"doc"})
    unplanned = sorted(set(ran) - mine)
    if not_run or unplanned:
        sys.exit(f"shard {shard} did not run its share: not run {not_run}, not planned {unplanned}")
    print(f"shard {shard} ran every target planned for it")


if __name__ == "__main__":
    command = sys.argv[1] if len(sys.argv) > 1 else ""
    if command in ("plan", "check"):
        check()
    elif command == "run" and len(sys.argv) == 3 and 1 <= int(sys.argv[2]) <= SHARDS:
        run(int(sys.argv[2]))
    else:
        sys.exit(__doc__)
