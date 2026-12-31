"""Compare npmassacre with npkill, and optionally an earlier build, on disposable trees.

Every scan has to report the same folders and sizes in every tool, or the run
stops. Prints Markdown. Requires Python 3 and Node.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
import fcntl
import json
import os
from pathlib import Path
import pty
import re
import select
import shutil
from statistics import median, quantiles
import struct
import sys
import tempfile
import termios
import time

HERE = Path(__file__).resolve().parent
RSS_UNIT = 1 if sys.platform == "darwin" else 1024


def fill(folder, files):
    folder.mkdir(parents=True, exist_ok=True)
    for i in range(files):
        (folder / f"{i}.js").write_text("export default 42")


def install(project, packages, folders=("",), files=20):
    """An installation with the given folders in every package."""
    project.mkdir(parents=True, exist_ok=True)
    (project / "package.json").write_text('{"private":true}')
    return [(project / "node_modules" / f"dep-{i}" / f, files) for i in range(packages) for f in folders]


def pnpm(root):
    modules = root / "app/node_modules"
    jobs = [(modules / f".pnpm/dep-{i}@1.0.0/node_modules/dep-{i}", 20) for i in range(500)]
    install(root / "app", 0)
    for folder, _ in jobs:
        folder.mkdir(parents=True)
        (modules / folder.name).symlink_to(folder)
    return jobs


def workspace(root):
    jobs = [job for i in range(24) for job in install(root / f"app-{i}", 50)]
    return jobs + [(root / f"repo-{i % 50}/src/subdir-{i}", 1) for i in range(2000)]


FIXTURES = {
    "Small project, 600 files": lambda root: install(root / "app", 30),
    "One app, 10,000 files": lambda root: install(root / "app", 500),
    "pnpm store, 10,000 files": pnpm,
    "Dependencies nested 12 deep, 7,200 files": lambda root: install(
        root / "app", 60, ["/".join(["node_modules/dep"] * n) for n in range(12)], 10),
    "24 apps, 24,000 files, 2,000 source folders": workspace,
    "Monorepo, 20 apps, 96,000 files": lambda root: [
        job for i in range(20) for job in
        install(root / f"packages/group-{i // 5}/app-{i}", 80, ["", "lib", "esm", "types"], 15)],
    "Source tree, 18,000 folders in one project": lambda root: install(root / "mono/app", 20) + [
        (root / f"mono/src/area-{a}/module-{m}/{f}", 2) for a in range(40) for m in range(150) for f in ["", "a", "b"]],
}


def build(root, name):
    with ThreadPoolExecutor(8) as pool:
        list(pool.map(lambda job: fill(*job), FIXTURES[name](root)))
    return root


def spawn(argv, stdin, stdout, stderr):
    # subprocess adds more time than npmassacre needs to start.
    files = [(os.POSIX_SPAWN_DUP2, fd, to) for to, fd in enumerate([stdin, stdout, stderr])]
    return os.posix_spawnp(argv[0], argv, ENV, file_actions=files)


def run(argv):
    """Returns wall milliseconds, peak MiB and the output of one command."""
    with tempfile.TemporaryFile() as out, open(os.devnull, "r+") as null:
        start = time.perf_counter_ns()
        pid = spawn(argv, null.fileno(), out.fileno(), null.fileno())
        _, status, usage = os.wait4(pid, 0)
        wall = (time.perf_counter_ns() - start) / 1e6
        if status:
            raise RuntimeError(f"{argv} failed with status {status}")
        out.seek(0)
        return wall, usage.ru_maxrss * RSS_UNIT / 2**20, out.read()


def drive(argv, *steps):
    """Runs a command on a terminal. Each step waits for a pattern, then types.
    Returns the milliseconds until every pattern and until the exit."""
    master, slave = pty.openpty()
    fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 40, 120, 0, 0))
    seen, times = b"", []
    start = time.perf_counter_ns()
    pid = spawn(argv, slave, slave, slave)
    os.close(slave)
    for pattern, keys in steps:
        while not (match := re.search(pattern, seen)):
            if not select.select([master], [], [], 60)[0]:
                raise RuntimeError(f"{argv} never printed {pattern}, only {seen[-300:]}")
            seen += os.read(master, 65536)
        times.append((time.perf_counter_ns() - start) / 1e6)
        seen = seen[match.end():]
        if keys:
            os.write(master, keys)
    try:
        while os.read(master, 65536):
            pass
    except OSError:
        pass  # Linux reports the closed terminal as an error.
    os.waitpid(pid, 0)
    os.close(master)
    return [*times, (time.perf_counter_ns() - start) / 1e6]


def table(title, *columns):
    print(f"\n| {title} | {' | '.join(columns)} |\n| --- |{' ---: |' * len(columns)}")


def cell(values):
    p90 = quantiles(values, n=10, method="inclusive")[-1] if len(values) > 1 else values[0]
    return f"{median(values):.2f} ({p90:.2f}) ms"


def compare(name, samples):
    """One row with the median and 90th percentile of each tool, and the speedup over the first."""
    first, last = median([*samples.values()][0]), median([*samples.values()][-1])
    print(f"| {name} | {' | '.join(map(cell, samples.values()))} | {first / last:.1f}× |", flush=True)


def rotate(tools, runs):
    """Every tool in each round, in a changing order. The first round is a warm-up."""
    names = list(tools)
    for i in range(runs + 1):
        for name in names[i % len(names):] + names[:i % len(names)]:
            yield name, i > 0


def scan(base, tools, runs):
    memory = {}
    for flags, mode in [([], "Sizes"), (["--no-size"], "Paths only")]:
        table(mode, *tools, "Speedup")
        for title in FIXTURES:
            root = base / re.sub(r"\W+", "-", title)
            if not root.exists():
                build(root, title)
            samples, reports = {name: [] for name in tools}, set()
            for name, counts in rotate(tools, runs):
                wall, rss, output = run([*tools[name], "--json", *flags, "-d", str(root)])
                reports.add(json.dumps(sorted((row["path"], row["size"]) for row in json.loads(output)["results"])))
                if counts:
                    samples[name].append(wall)
                    memory.setdefault(name, []).append(rss)
            if len(reports) != 1 or reports == {"[]"}:
                raise RuntimeError(f"The tools disagree about {title}: {reports}")
            compare(title, samples)
    print("\nPeak memory: " + ", ".join(f"{name} {max(m):.1f} MiB" for name, m in memory.items()))


def first(base, tools, runs):
    """Time until the terminal shows the first folder, not counting the path in the header."""
    table("First folder on screen", *tools, "Speedup")
    for title in ["Small project, 600 files", "Monorepo, 20 apps, 96,000 files"]:
        root = base / re.sub(r"\W+", "-", title)
        if not root.exists():
            build(root, title)
        samples = {name: [] for name in tools}
        for name, counts in rotate(tools, runs):
            shown, _ = drive([*tools[name], "-d", str(root)], (rb"(?<![\w-])app(?!s)", b"q"))
            if counts:
                samples[name].append(shown)
        compare(title, samples)


def delete(base, tools, runs):
    """Whole commands that find and remove one installation, confirmation included."""
    table("Remove one app", *tools, "Speedup")
    for title in ["Small project, 600 files", "One app, 10,000 files"]:
        samples = {name: [] for name in tools}
        for name, counts in rotate(tools, runs):
            root = build(base / "disposable", title)
            if name == "npkill":
                took = run([*tools[name], "--delete-all", "-y", "--no-size", "-d", str(root)])[0]
            else:
                took = drive([*tools[name], "--no-size", "-d", str(root)], (rb"enter review", b"a"),
                             (rb"1 selected", b"\r"), (rb"\[y/N\]", b"y\n"), (rb"Removed 1 of 1", b""))[-1]
            if (root / "app/node_modules").exists() or not (root / "app/package.json").exists():
                raise RuntimeError(f"{name} did not remove exactly the installation")
            shutil.rmtree(root)
            if counts:
                samples[name].append(took)
        compare(title, samples)


def floor(tools, runs):
    """What the operating system needs to start and reap a process."""
    empty = {"node -e 0": ["node", "-e", "0"], "npmassacre --version": [*tools["npmassacre"], "--version"],
             "true": ["true"]}
    samples = {name: [] for name in empty}
    for name, counts in rotate(empty, runs):
        if counts:
            samples[name].append(run(empty[name])[0])
    table("Process startup", *empty)
    print("| Start and exit | " + " | ".join(map(cell, samples.values())) + " |")
    for name, command in tools.items():
        if name != "npkill":
            print(f"\n{name}: {os.path.getsize(command[0]):,} bytes")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("npkill", type=Path, help="path to npkill 1.0.0 lib/cli.js")
    parser.add_argument("--binary", type=Path, default=HERE / "npmassacre")
    parser.add_argument("--previous", type=Path, help="an earlier npmassacre binary to include")
    parser.add_argument("--runs", type=int, default=15)
    parser.add_argument("--only", nargs="+", choices=["floor", "scan", "first", "delete"],
                        default=["floor", "scan", "first", "delete"])
    args = parser.parse_args()
    if args.runs < 1:
        parser.error("use at least one run")
    tools = {"npkill": ["node", str(args.npkill.resolve()), "-t", "node_modules", "--no-age"]}
    if args.previous:
        tools["previous"] = [str(args.previous.resolve())]
    tools["npmassacre"] = [str(args.binary.resolve())]
    for path in [args.npkill, args.binary, args.previous]:
        if path and not path.is_file():
            parser.error(f"no file at {path}")
    with tempfile.TemporaryDirectory() as tmp:
        base = Path(tmp).resolve()
        ENV.update(HOME=str(base), TERM="xterm-256color", NO_COLOR="1")
        print(f"Median and 90th percentile of {args.runs} warm runs. Lower is better.")
        if "floor" in args.only:
            floor(tools, args.runs)
        for section in [scan, first, delete]:
            if section.__name__ in args.only:
                section(base, tools, args.runs)


ENV = dict(os.environ)

if __name__ == "__main__":
    main()
