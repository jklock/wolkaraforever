#!/usr/bin/env python3
"""Compare committed CPUProbe implementations with matched, alternating host samples.

Each commit's own layer patches and overlays are materialized before timing, so
implementation fixes are included and the workload/reference stays pinned.
This runs only the project's synthetic scalar/load-store loops on the Mac.
It does not measure native guest APIs, startup, frames, games or physical devices.
"""
import argparse
import datetime
import io
import json
from pathlib import Path
import platform
import re
import shutil
import statistics
import subprocess
import tarfile
import tempfile

ROOT = Path(__file__).resolve().parents[2]
FILES = ("GuestCPU.c", "GuestCPU.h", "GuestMemory.c", "GuestMemory.h",
         "CPUProbe.c", "CPUProbe.h", "CPUProbeProgram.S")


def run(*args, cwd=ROOT):
    return subprocess.check_output(args, cwd=cwd, text=True, stderr=subprocess.STDOUT)


def extract(sha, paths, destination):
    data = subprocess.check_output(
        ["git", "archive", "--format=tar", sha, "--", *sorted(paths)], cwd=ROOT)
    with tarfile.open(fileobj=io.BytesIO(data)) as archive:
        try:
            archive.extractall(destination, filter="data")
        except TypeError:
            archive.extractall(destination)


def snapshot(ref, target):
    sha = run("git", "rev-parse", "--verify", ref + "^{commit}").strip()
    tree = Path(tempfile.mkdtemp(prefix="layer-", dir=target.parent))
    try:
        mapping = run("git", "show", sha + ":wolkaraforever/overlay.map")
        paths = {"platform", "wolkaraforever"}
        for line in mapping.splitlines():
            text = line.strip()
            if not text or text.startswith("#"):
                continue
            fields = text.split()
            if len(fields) >= 3:
                paths.add(fields[0].split("/", 1)[0])
        extract(sha, paths, tree)
        platform_tree = tree / "platform"
        layer_tree = tree / "wolkaraforever"
        apply_tool = layer_tree / "tools" / "apply.sh"
        result = subprocess.run(
            ["bash", str(apply_tool), str(platform_tree)], cwd=tree, text=True,
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        if result.returncode != 0:
            raise SystemExit("CPU comparison could not prepare " + ref + ":\n" + result.stdout)
        for name in FILES:
            source = platform_tree / "runtime" / name
            if not source.is_file():
                raise SystemExit("CPU comparison is missing runtime/" + name)
            shutil.copyfile(source, target / name)
    finally:
        shutil.rmtree(tree, ignore_errors=True)
    return sha


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", required=True)
    parser.add_argument("--candidate", default="HEAD")
    parser.add_argument("--samples", type=int, default=7)
    parser.add_argument("--iterations", type=int, default=20000000)
    args = parser.parse_args()
    if args.samples < 5 or not 2000000 <= args.iterations <= 100000000:
        parser.error("require at least five pairs and 2,000,000 through 100,000,000 iterations")
    if platform.system() != "Darwin" or platform.machine() != "arm64":
        parser.error("the synthetic native reference requires an arm64 Mac")
    build = ROOT / "build/cpu-comparison"
    build.mkdir(parents=True, exist_ok=True)
    directory = Path(tempfile.mkdtemp(prefix="matched-", dir=build))
    shas, sources = {}, {}
    for label, ref in (("baseline", args.baseline), ("candidate", args.candidate)):
        source = directory / label
        source.mkdir()
        shas[label] = snapshot(ref, source)
        sources[label] = source
        (source / "main.c").write_text('#include "CPUProbe.h"\nint main(void) { return '
                                      f'guest_cpu_probe(stdout,{args.iterations})?0:1; }}\n')
    # Keep the independent workload/reference identical; only implementation changes are timed.
    for name in ("CPUProbe.c", "CPUProbe.h", "CPUProbeProgram.S", "main.c"):
        if (sources["baseline"] / name).read_bytes() != (sources["candidate"] / name).read_bytes():
            raise SystemExit("CPU comparison requires the same workload and reference: " + name)
    result = {"source": shas, "host": platform.platform(), "machine": platform.machine(),
              "compiler": run("xcrun", "clang", "--version"), "xcode": run("xcodebuild", "-version"),
              "iterations": args.iterations, "pairs": args.samples, "configurations": {},
              "scope": "Synthetic interpreter scalar/load-store only; no gameplay or iPad claim."}
    for configuration, flags in (("release", ["-O2"]),
                                  ("sanitized", ["-O1", "-g", "-fsanitize=address,undefined",
                                                 "-fno-omit-frame-pointer"])):
        values = {label: [] for label in sources}
        for label, source in sources.items():
            command = ["xcrun", "clang", "-std=c11", "-D_DARWIN_C_SOURCE", "-Wall", "-Wextra", "-Werror",
                       *flags, "-I" + str(source), *(str(source / name) for name in
                       ("GuestMemory.c", "GuestCPU.c", "CPUProbe.c", "CPUProbeProgram.S", "main.c")),
                       "-o", str(source / configuration)]
            run(*command)
            run(str(source / configuration))  # Untimed warm-up, including differential assertions.
        for pair in range(args.samples):
            order = ("baseline", "candidate") if pair % 2 == 0 else ("candidate", "baseline")
            for label in order:
                text = run(str(sources[label] / configuration))
                times = [float(value) for value in re.findall(r"^interpreter ([0-9.]+)s,", text, re.M)]
                if len(times) != 2 or "FAIL" in text or text.count("PASS:") != 2:
                    raise SystemExit("CPU comparison has no complete passing sample")
                values[label].append(times)
                (directory / f"{configuration}-{pair}-{label}.log").write_text(text)
        summary = {}
        for index, workload in enumerate(("scalar", "load_store")):
            row = {}
            for label in values:
                samples = [pair[index] for pair in values[label]]
                row[label] = {"seconds": samples, "median": statistics.median(samples),
                              "minimum": min(samples), "maximum": max(samples)}
            ratios = [(candidate[index] / baseline[index] - 1) * 100
                      for baseline, candidate in zip(values["baseline"], values["candidate"])]
            row["paired_percent_change"] = {"median": statistics.median(ratios),
                                             "minimum": min(ratios), "maximum": max(ratios)}
            summary[workload] = row
            print(f"{configuration} {workload}: paired elapsed change median={statistics.median(ratios):+.2f}% "
                  f"range={min(ratios):+.2f}%..{max(ratios):+.2f}%", flush=True)
        result["configurations"][configuration] = summary
    report = ROOT / "logs/performance"
    report.mkdir(parents=True, exist_ok=True)
    stamp = datetime.datetime.now(datetime.timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    path = report / (shas["candidate"][:7] + "-" + stamp + ".json")
    path.write_text(json.dumps(result, indent=2) + "\n")
    print(result["scope"])
    print("CPU comparison report: " + str(path))


if __name__ == "__main__":
    main()
