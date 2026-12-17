#!/usr/bin/env python3
"""Enforce 70% application line coverage, deduplicated across the two runtimes."""

import argparse
import json
import math
from pathlib import Path
import re
import subprocess
import sys


def source_path(recorded, root=None, recorded_root=None):
    """Rebase Xcode/LCOV paths from a different runner's checkout."""
    path = Path(recorded).resolve()
    if recorded_root is None:
        return path
    try:
        return root / path.relative_to(recorded_root.resolve())
    except ValueError:
        return None


def application_lines(report, root, recorded_root=None):
    """Require every production Swift file, including files absent from the build."""
    sources = {path.resolve() for path in (root / "GameJournal").rglob("*.swift")}
    if not sources:
        raise ValueError("No application Swift sources found")
    if not isinstance(report, dict) or not isinstance(report.get("targets"), list):
        raise ValueError("Missing xccov targets")
    found = {}
    for target in report["targets"]:
        if not isinstance(target, dict) or not isinstance(target.get("files"), list):
            raise ValueError("Invalid xccov target/files")
        for entry in target["files"]:
            if not isinstance(entry, dict) or not isinstance(entry.get("path"), str):
                raise ValueError("Invalid xccov file path")
            path = source_path(entry["path"], root, recorded_root)
            if path not in sources:
                continue  # Test, toolchain-generated, and third-party files only.
            covered, total = entry.get("coveredLines"), entry.get("executableLines")
            fraction = entry.get("lineCoverage")
            if (type(covered) is not int or type(total) is not int
                    or total <= 0 or not 0 <= covered <= total
                    or type(fraction) not in (int, float) or not math.isfinite(fraction)
                    or not math.isclose(fraction, covered / total, abs_tol=1e-8)):
                raise ValueError(f"Invalid coverage counts for {path.name}")
            if path in found:
                raise ValueError(f"Duplicate coverage for {path.name}; do not double-count targets")
            found[path] = (covered, total)
    missing = sources - found.keys()
    if missing:
        raise ValueError("Missing production coverage: " + ", ".join(sorted(p.name for p in missing)))
    return found


NATIVE_SOURCES = {"Models.swift", "Store.swift"}
XCCOV_LINE = re.compile(r"\s*(\d+):\s*(\*|\d+)(?:\s*\[.*)?")
XCCOV_REGION = re.compile(r"\s*\(\d+\s*,\s*\d+\s*,\s*\d+\)(?:\s*,)?\s*")


def archive_lines(output, source, last_line):
    # The archive is indexed by physical source line; the xccov report's
    # per-function totals can count overlapping lines more than once.
    lines = {}
    seen = set()
    for raw in output.splitlines():
        row = raw.strip()
        if not row or row == "]" or XCCOV_REGION.fullmatch(row):
            continue
        match = XCCOV_LINE.fullmatch(row)
        if not match:
            raise ValueError(f"Invalid iOS coverage row for {source.name}: {row!r}")
        number = int(match[1])
        if not 1 <= number <= last_line or number in seen:
            raise ValueError(f"Invalid or duplicate iOS coverage line for {source.name}: {number}")
        seen.add(number)
        if match[2] != "*":
            lines[number] = int(match[2]) > 0
    if not lines:
        raise ValueError(f"Missing executable iOS lines for {source.name}")
    return lines


def union_into(destination, source):
    for line, hit in source.items():
        destination[line] = destination.get(line, False) or hit


def native_lines(reports, sources, root=None, recorded_root=None):
    expected = {source for source in sources
                if source.parent.name == "GameJournal" and source.name in NATIVE_SOURCES}
    if {source.name for source in expected} != NATIVE_SOURCES:
        raise ValueError("Missing expected Swift sources for native coverage")
    result = {}
    for report in reports:
        current = None
        seen = {}
        for row in report.read_text().splitlines():
            if row.startswith("SF:"):
                if current is not None:
                    raise ValueError(f"Unterminated native coverage file in {report.name}")
                path = Path(row[3:])
                if not path.is_absolute():
                    raise ValueError(f"Expected an absolute coverage path in {report.name}")
                current = source_path(path, root, recorded_root) or path
            elif row.startswith("DA:") and current in expected:
                fields = row[3:].split(",")
                if len(fields) not in (2, 3) or not all(field.isascii() and field.isdecimal() for field in fields[:2]):
                    raise ValueError(f"Invalid native coverage row in {report.name}")
                number, count = map(int, fields[:2])
                file_lines = seen.setdefault(current, {})
                if not 1 <= number <= sources[current] or number in file_lines:
                    raise ValueError(f"Invalid or duplicate native coverage line for {current.name}: {number}")
                file_lines[number] = count > 0
            elif row == "end_of_record":
                if current in expected and current not in seen:
                    raise ValueError(f"Missing executable native lines for {current.name}")
                current = None
        if current is not None or not seen:
            raise ValueError(f"Missing or incomplete native coverage in {report.name}")
        for path, lines in seen.items():
            union_into(result.setdefault(path, {}), lines)
    if set(result) != expected or not all(any(lines.values()) for lines in result.values()):
        raise ValueError("Missing executed native coverage for Models.swift or Store.swift")
    return result


def archive_paths(bundle, sources, root=None, recorded_root=None):
    output = subprocess.run(
        ["xcrun", "xccov", "view", "--archive", "--file-list", str(bundle)],
        check=True, capture_output=True, text=True, timeout=30,
    ).stdout
    paths = {}
    for raw in output.splitlines():
        path = Path(raw)
        if not path.is_absolute():
            continue
        source = source_path(path, root, recorded_root)
        if source in sources:
            if source in paths:
                raise ValueError(f"Duplicate path in iOS coverage archive: {source.name}")
            # xccov lookup requires the spelling recorded by Xcode, even for
            # equivalent paths such as /tmp and /private/tmp.
            paths[source] = path
    if paths.keys() != sources.keys():
        missing = sources.keys() - paths.keys()
        raise ValueError("Missing iOS archived source: " + ", ".join(sorted(p.name for p in missing)))
    return paths


def read_archive(bundle, source):
    return subprocess.run(
        ["xcrun", "xccov", "view", "--archive", "--file", str(source), str(bundle)],
        check=True, capture_output=True, text=True, timeout=30,
    ).stdout


def combined_lines(ios_files, native_reports, bundle):
    source_lengths = {source: len(source.read_text().splitlines()) for source in ios_files}
    native = native_lines(native_reports, source_lengths)
    archived = archive_paths(bundle, ios_files)
    counts = {}
    ios_hit = ios_total = added_hits = 0
    for source in sorted(ios_files):
        lines = archive_lines(read_archive(bundle, archived[source]), source, source_lengths[source])
        simulator_hits = sum(lines.values())
        ios_hit += simulator_hits
        ios_total += len(lines)
        union_into(lines, native.get(source, {}))
        covered = sum(lines.values())
        added_hits += covered - simulator_hits
        counts[source] = covered, len(lines)
    return counts, ios_hit, ios_total, added_hits


def coverage_summary(files, root, detail=()):
    covered = sum(value[0] for value in files.values())
    total = sum(value[1] for value in files.values())
    passed = covered * 10 >= total * 7  # Exact boundary; never round 69.999% up to a pass.
    lines = ["## Application line coverage", "", "| File | Covered | Total | Coverage |",
             "| --- | ---: | ---: | ---: |"]
    for path, (hit, count) in sorted(files.items()):
        lines.append(f"| {path.relative_to(root)} | {hit} | {count} | {100 * hit / count:.2f}% |")
    lines += [f"| **Total** | **{covered}** | **{total}** | **{100 * covered / total:.2f}%** |",
              "", *detail, f"{'PASS' if passed else 'FAIL'}: {covered}/{total} application lines "
              f"covered ({100 * covered / total:.4f}%); minimum 70.0%."]
    return "\n".join(lines) + "\n", 0 if passed else 1


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("report", type=Path, help="xcrun xccov view --report --json result.xcresult")
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parents[2])
    parser.add_argument("--native-lcov", action="append", type=Path, help="Fast Swift LCOV report; repeat for each binary")
    parser.add_argument("--xcresult", type=Path, help="Result bundle providing iOS source-line counts")
    parser.add_argument("--summary", type=Path, help="Write Markdown for the Actions job summary")
    args = parser.parse_args()
    try:
        files = application_lines(json.loads(args.report.read_text()), args.root.resolve())
        if bool(args.native_lcov) != bool(args.xcresult):
            raise ValueError("A native LCOV report and the iOS result bundle are both required for combined coverage")
        detail = []
        if args.native_lcov:
            files, ios_hit, ios_total, added_hits = combined_lines(files, args.native_lcov, args.xcresult)
            detail = [
                f"iOS only (unique source lines): {ios_hit}/{ios_total} ({ios_hit / ios_total:.2%}).",
                f"Fast Swift covered {added_hits} additional application source lines.",
                "",
            ]
        message, status = coverage_summary(files, args.root.resolve(), detail)
    except (OSError, ValueError, TypeError, subprocess.SubprocessError) as error:
        message = f"FAIL: application coverage missing or invalid: {error}\n"
        status = 1
    print(message, end="")
    if args.summary:
        args.summary.write_text(message)
    return status


if __name__ == "__main__":
    sys.exit(main())
