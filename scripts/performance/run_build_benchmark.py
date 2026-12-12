#!/usr/bin/env python3
"""Measure clean or incremental Ninja builds for all or selected targets.

Start from a configured, up-to-date Ninja directory. Source contents and
timestamps are preserved. Keep compiler, configuration, job count, machine, and
compiler-cache settings identical for both revisions. Configure AUTOUIC
baselines with -DCMAKE_AUTOGEN_VERBOSE=ON if you want ui_generations to observe
AUTOUIC uic invocations.
"""

import argparse
import json
import os
from pathlib import Path
import resource
import subprocess
import time


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--build", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--source", type=Path)
    parser.add_argument("--clean", action="store_true")
    parser.add_argument("--target", action="append", default=[])
    parser.add_argument("--jobs", type=int, default=2)
    parser.add_argument("--repeat", type=int, default=3)
    args = parser.parse_args()
    if args.repeat < 1 or args.jobs < 1 or (not args.clean and args.source is None):
        parser.error("use positive --jobs/--repeat and either --clean or --source")
    args.output.mkdir(parents=True, exist_ok=False)
    original = args.source.stat() if args.source else None
    build_cmd = ["cmake", "--build", str(args.build), "-j", str(args.jobs)]
    if args.target:
        build_cmd.extend(["--target", *args.target])
    results = []
    try:
        for number in range(args.repeat):
            if args.clean:
                clean_cmd = ["ninja", "-C", str(args.build), "-t", "clean", *args.target]
                subprocess.run(clean_cmd, check=True, stdout=subprocess.DEVNULL)
            if args.source:
                args.source.touch()
            before = resource.getrusage(resource.RUSAGE_CHILDREN)
            started = time.perf_counter()
            result = subprocess.run(build_cmd, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
            elapsed = time.perf_counter() - started
            after = resource.getrusage(resource.RUSAGE_CHILDREN)
            (args.output / f"{number}.log").write_text(result.stdout)
            if result.returncode:
                raise RuntimeError(f"Build failed: {args.output / f'{number}.log'}")
            row = {
                "elapsed_seconds": elapsed,
                "cpu_seconds": after.ru_utime + after.ru_stime - before.ru_utime - before.ru_stime,
                "cxx_compilations": result.stdout.count("Building CXX object"),
                "ui_generations": sum("Generating ui_" in line or "AutoUic: Generating " in line
                                      for line in result.stdout.splitlines()),
            }
            if args.source:
                row["source_compilations"] = sum("Building CXX object" in line and args.source.name in line
                                                 for line in result.stdout.splitlines())
            results.append(row)
            print(json.dumps(row), flush=True)
    finally:
        if original:
            os.utime(args.source, ns=(original.st_atime_ns, original.st_mtime_ns))
    (args.output / "results.json").write_text(json.dumps(results, indent=2) + "\n")


if __name__ == "__main__":
    main()
