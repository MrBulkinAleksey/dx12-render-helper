"""Summarize complete helper GPU timing windows. Python 3, no dependencies."""
import argparse
from pathlib import Path
import re
from statistics import median

TOTAL = re.compile(r"DXR GPU \((\d+) frames avg\): total ([\d.]+) ms \(trace ([\d.]+), fill ([\d.]+)")
JOIN = re.compile(r"DXR resolve GPU avg ms: join and setup ([\d.]+)")
SURFACE = re.compile(r"DXR surface GPU avg ms: diffuse hits [\d.]+, sun ([\d.]+), local ([\d.]+)")
WINDOW = re.compile(r"DXR GPU window: median ([\d.]+) ms, width (\d+)-(\d+), height (\d+)-(\d+)")
TAIL = re.compile(r"DXR GPU p95 ([\d.]+) ms p99 ([\d.]+) ms, target ([\d.]+) ms, pressure ([\d.]+)")


def windows(lines):
    current = None
    for line in lines:
        match = TOTAL.search(line)
        if match:
            frames, _, trace, fill = match.groups()
            current = dict(frames=int(frames), trace=float(trace), fill=float(fill))
            continue
        if current is None:
            continue
        match = JOIN.search(line)
        if match:
            current["join"] = float(match[1])
        match = SURFACE.search(line)
        if match:
            current.update(sun=float(match[1]), local=float(match[2]))
        match = WINDOW.search(line)
        if match:
            current.update(p50=float(match[1]), size=tuple(map(int, match.groups()[1:])))
        match = TAIL.search(line)
        if match:
            if "size" in current:
                current.update(zip(("p95", "p99", "target", "pressure"), map(float, match.groups())))
                yield current
            current = None


def interval(low, high):
    return str(low) if low == high else f"{low}–{high}"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--skip", type=int, default=0, help="discard N warm-up windows from each log")
    parser.add_argument("logs", type=Path, nargs="+")
    args = parser.parse_args()
    if args.skip < 0:
        parser.error("--skip must be non-negative")
    columns = ("p50", "p95", "p99", "trace", "fill", "sun", "local", "join", "target", "pressure")
    print("| Log | Frames | Resolution | " + " | ".join(columns) + " |")
    print("|---" * (len(columns) + 3) + "|")
    for path in args.logs:
        try:
            with path.open(encoding="utf-8", errors="replace") as stream:
                rows = list(windows(stream))[args.skip:]
        except OSError as error:
            parser.error(str(error))
        if not rows:
            parser.error(f"{path} has no complete timing windows after warm-up")
        w0, w1, h0, h1 = zip(*(row["size"] for row in rows))
        size = f"{interval(min(w0), max(w1))}×{interval(min(h0), max(h1))}"
        values = [str(path).replace("|", r"\|"), str(sum(row["frames"] for row in rows)), size]
        for key in columns:
            data = [row[key] for row in rows if key in row]
            values.append(f"{median(data):.3f}" if data else "—")
        print("| " + " | ".join(values) + " |")


if __name__ == "__main__":
    main()
