"""Compare npkill and npmassacre over identical, disposable trees. Requires Python 3 and Node."""
import argparse
import json
import os
from pathlib import Path
from statistics import median
import subprocess
import tempfile
import time

HERE = Path(__file__).resolve().parent


def project(root, packages, pnpm=False):
    root.mkdir()
    (root / "package.json").write_text('{"private":true}')
    (root / "package-lock.json").write_text('{"lockfileVersion":3}')
    (root / "index.js").write_text("export default 1")
    modules = root / "node_modules"
    for i in range(packages):
        name = f"dep-{i}"
        package = modules / name
        if pnpm:
            package = modules / ".pnpm" / f"{name}@1.0.0" / "node_modules" / name
        package.mkdir(parents=True)
        if pnpm:
            (modules / name).symlink_to(package.relative_to(modules))
        for j in range(20):
            (package / f"{j}.js").write_text("export default 42")
    return str(modules)


def measure(command, root, home, sizes):
    args = [*command, "--json"] + ([] if sizes else ["--no-size"])
    env = {**os.environ, "HOME": str(home), "NO_COLOR": "1"}
    start = time.perf_counter_ns()
    output = subprocess.check_output(args, cwd=root, env=env, timeout=120)
    wall_ms = (time.perf_counter_ns() - start) / 1e6
    data = json.loads(output)
    scan_ms = data["scan_ns"] / 1e6 if "scan_ns" in data else data["meta"]["runDuration"]
    rows = sorted((row["path"], row["size"]) for row in data["results"])
    return rows, wall_ms, scan_ms


def compare(name, root, paths, commands, runs):
    for sizes in [False, True]:
        timings = [[], []]
        for run in range(runs + 1):
            # Alternate order and discard one warmup for both executables.
            results = []
            for i in ([1, 0] if run % 2 else [0, 1]):
                rows, wall_ms, scan_ms = measure(commands[i], root, root.parent, sizes)
                if [p for p, _ in rows] != sorted(paths):
                    raise RuntimeError(f"Unexpected paths from {commands[i]}")
                if any((n is None) == sizes for _, n in rows):
                    raise RuntimeError("Missing or unexpected size")
                results.append(rows)
                if run:
                    timings[i].append((wall_ms, scan_ms))
            if results[0] != results[1]:
                raise RuntimeError("Folder sizes differ")
        print(f"{name} / {'with sizes' if sizes else 'paths only'}")
        for index, metric in enumerate(["whole command", "reported scan"]):
            baseline, native = [median(pair[index] for pair in log) for log in timings]
            ratio = f"{baseline / native:.1f}x" if native else "unmeasurable"
            print(f"  {metric:15s} {baseline:9.3f} ms  {native:10.6f} ms  {ratio:>9s}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("npkill", type=Path, help="Path to npkill 1.0.0 lib/cli.js")
    parser.add_argument("--binary", type=Path, default=HERE / "npmassacre")
    parser.add_argument("--runs", type=int, default=15)
    args = parser.parse_args()
    if args.runs < 1:
        parser.error("Use at least one run")
    for path in [args.npkill, args.binary]:
        if not path.is_file():
            parser.error(f"Missing executable or CLI script at {path}")
    commands = [["node", args.npkill.resolve(strict=True), "-t", "node_modules", "--no-age"],
                [args.binary.resolve(strict=True)]]
    print(f"Median of {args.runs} runs          npkill      npmassacre     ratio")
    with tempfile.TemporaryDirectory() as tmp:
        base = Path(tmp).resolve()
        single = base / "package"
        one = project(single, 500)
        compare("1 package, 10,000 dependency files", single, [one], commands, args.runs)
        pnpm = base / "pnpm"
        store = project(pnpm, 500, pnpm=True)
        compare("pnpm layout, 10,000 dependency files", pnpm, [store], commands, args.runs)
        work = base / "workspace"
        work.mkdir()
        many = [project(work / f"app-{i}", 50) for i in range(24)]
        for i in range(2000):
            d = work / f"repo-{i % 50}" / "src" / f"subdir-{i}"
            d.mkdir(parents=True)
            (d / "index.ts").touch()
        compare("24 apps, 24,000 dependency files + 2,000 source dirs", work, many, commands, args.runs)


if __name__ == "__main__":
    main()
