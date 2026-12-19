#!/usr/bin/env python3
"""Median and p95 of every timing in Hyperglide's perf-metrics.jsonl, per route (see docs/PERFORMANCE.md).

    scripts/perf-summary.py                                  # the app's own file
    scripts/perf-summary.py --version 0.3.1 --mode ptt       # only these rows
    scripts/perf-summary.py old.jsonl --since 2026-12-18
"""
import argparse
import json
import math
import os
import statistics
import sys

DEFAULT = "~/Library/Caches/Hyperglide/perf-metrics.jsonl"
# In the order things happen; fields not listed here follow, sorted by name.
ORDER = """holdElapsedMs micRunningMs audioFirstSampleMs audioFirstBufferMs micStartMs recognizerSetupMs engineStartMs
engineQueueMs engineCreateMs engineInputMs engineDeviceMs engineTapMs enginePrepareMs engineRunMs hotkeyUpMs commitWaitMs micStopMs
asrDecodeMs transcriptReadyMs localCommandParseMs instantParseMs perceptionMs perceptionAxReadMs perceptionAxWalkMs
perceptionScreenshotMs jpegEncodeMs noteCaptureMs sendToFirstThinkingMs thinkingMs sendToFirstTextMs
firstTextToFirstVisibleSayMs inputEndToFirstVisibleSayMs turnMs allTurnsMs totalMs turns durationMs apiDurationMs
inputTokens outputTokens cacheReadTokens cacheCreationTokens textChars""".split()


def p95(values):
    """Nearest rank: a value that was really measured (with fewer than 20 rows, the slowest one)."""
    return sorted(values)[math.ceil(0.95 * len(values)) - 1]


def show(value):
    return f"{value:.2f}".rstrip("0").rstrip(".")


def load(path):
    rows, broken = [], 0
    with open(os.path.expanduser(path), encoding="utf-8") as lines:
        for line in filter(str.strip, lines):
            try:
                rows.append(json.loads(line))
            except ValueError:
                broken += 1
    if broken:
        print(f"skipped {broken} unreadable line(s)", file=sys.stderr)
    return rows


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("file", nargs="?", default=DEFAULT)
    for name in ("route", "mode", "model", "effort", "outcome", "version", "commitReason"):
        parser.add_argument(f"--{name}")
    parser.add_argument("--since", help="keep rows from this UTC time on, e.g. 2026-12-18 or 2026-12-18T14:00")
    options = parser.parse_args()
    try:
        rows = load(options.file)
    except OSError as error:
        sys.exit(f"{error.filename}: {error.strerror}. Turn the log on: "
                 "defaults write app.hyperglide.mac perfLogEnabled -bool YES")
    for name in ("route", "mode", "model", "effort", "outcome", "version", "commitReason"):
        wanted = getattr(options, name)
        if wanted:
            rows = [row for row in rows if row.get(name) == wanted]
    if options.since:
        rows = [row for row in rows if row.get("ts", "") >= options.since]
    if not rows:
        sys.exit("no matching rows")

    groups = {}
    for row in rows:
        name = row.get("route", "?") if row.get("kind") == "interaction" else "events"
        groups.setdefault(name, []).append(row)
    for name, members in sorted(groups.items(), key=lambda group: (group[0] == "events", group[0])):
        print(f"\n{name}: {len(members)} row(s)")
        print(f"  {'field':<30}{'n':>5}{'median':>11}{'p95':>11}")
        numeric = {key for row in members for key, value in row.items()
                   if key != "v" and isinstance(value, (int, float))}
        for key in sorted(numeric, key=lambda key: (ORDER.index(key) if key in ORDER else len(ORDER), key)):
            values = [row[key] for row in members if key in row]
            print(f"  {key:<30}{len(values):>5}{show(statistics.median(values)):>11}{show(p95(values)):>11}")


if __name__ == "__main__":
    main()
