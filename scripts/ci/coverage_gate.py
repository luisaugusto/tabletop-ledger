#!/usr/bin/env python3
"""Fail closed on xccov application line coverage below 70%. No dependencies."""

import argparse
import json
import math
from pathlib import Path
import sys


def application_lines(report, root):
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
            path = Path(entry["path"]).resolve()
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


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("report", type=Path, help="xcrun xccov view --report --json result.xcresult")
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parents[2])
    parser.add_argument("--summary", type=Path, help="Write Markdown for the Actions job summary")
    args = parser.parse_args()
    try:
        files = application_lines(json.loads(args.report.read_text()), args.root.resolve())
        covered = sum(value[0] for value in files.values())
        total = sum(value[1] for value in files.values())
        passed = covered * 10 >= total * 7  # Exact boundary; never round 69.999% up to a pass.
        lines = ["## Application line coverage", "", "| File | Covered | Total | Coverage |",
                 "| --- | ---: | ---: | ---: |"]
        for path, (hit, count) in sorted(files.items()):
            lines.append(f"| {path.relative_to(args.root.resolve())} | {hit} | {count} | {100 * hit / count:.2f}% |")
        lines += [f"| **Total** | **{covered}** | **{total}** | **{100 * covered / total:.2f}%** |",
                  "", f"{'PASS' if passed else 'FAIL'}: {covered}/{total} application lines "
                  f"covered ({100 * covered / total:.4f}%); minimum 70.0%."]
        message = "\n".join(lines) + "\n"
        status = 0 if passed else 1
    except (OSError, ValueError, TypeError) as error:
        message = f"FAIL: application coverage missing or invalid: {error}\n"
        status = 1
    print(message, end="")
    if args.summary:
        args.summary.write_text(message)
    return status


if __name__ == "__main__":
    sys.exit(main())
