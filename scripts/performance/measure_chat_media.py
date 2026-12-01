#!/usr/bin/env python3
# Copyright The Mumble Developers. All rights reserved.
# Use of this source code is governed by a BSD-style license
# that can be found in the LICENSE file at the root of the
# Mumble source tree or at <https://www.mumble.info/LICENSE>.

"""Compare real Log::videoToImg calls in two identically configured test runners.

Build both revisions with the TestAnimatedImages benchmark/compatibility fixture.
Copy each TestGuiRunner outside its build directory before changing revisions.
This measures data-URL construction, not WebM decoding or playback.
"""

import argparse
import json
import os
from pathlib import Path
import statistics
import subprocess
import xml.etree.ElementTree as ET


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", type=Path, required=True)
    parser.add_argument("--candidate", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--repeat", type=int, default=3)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=False)
    samples = {"baseline": {}, "candidate": {}}
    env = {**os.environ, "QT_QPA_PLATFORM": "offscreen", "MUMBLE_BENCHMARK_MEDIA": "1"}
    for number in range(args.repeat):
        for label in ("baseline", "candidate"):
            prefix = args.output / f"{label}-{number}"
            result = subprocess.run(
                [str(getattr(args, label).resolve()), "TestAnimatedImages", "dataUrlCompatibility",
                 "mediaEmbeddingBenchmark", "-median", "5", "-o", f"{prefix}.txt,txt",
                 "-o", f"{prefix}.xml,xml"], env=env, capture_output=True, text=True)
            prefix.with_suffix(".log").write_text(result.stdout + result.stderr)
            result.check_returncode()
            for metric in ET.parse(prefix.with_suffix(".xml")).iter("BenchmarkResult"):
                if metric.attrib["metric"] != "WalltimeMilliseconds":
                    raise RuntimeError("Unexpected benchmark metric")
                samples[label].setdefault(metric.attrib["tag"], []).append(float(metric.attrib["value"]))
            print(f"Completed {label} sample {number + 1}/{args.repeat}", flush=True)
    if samples["baseline"].keys() != samples["candidate"].keys() or not samples["baseline"]:
        raise RuntimeError("Benchmark cases differ between revisions")
    summary = {}
    for label, cases in samples.items():
        summary[label] = {}
        for name, values in cases.items():
            if len(values) != args.repeat:
                raise RuntimeError("Missing benchmark observations")
            summary[label][name] = {"median_ms": statistics.median(values),
                                    "min_ms": min(values), "max_ms": max(values), "samples_ms": values}
    (args.output / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")


if __name__ == "__main__":
    main()
