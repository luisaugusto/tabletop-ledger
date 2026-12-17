#!/usr/bin/env python3
"""Partition Xcode's enabled test inventory and union the three coverage exports."""
import argparse
import json
from pathlib import Path
import re
import subprocess
import sys
import uuid

from coverage_gate import (
    application_lines, archive_lines, archive_paths, coverage_summary,
    native_lines, read_archive, union_into,
)


ROOT = Path(__file__).resolve().parents[2]
SHARDS = 3
IDENTIFIER = re.compile(r"\w+/\w+/test\w+(?:\(\))?")
TARGETS = {"GameJournalTests", "GameJournalUITests"}


def read_json(path):
    return json.loads(path.read_text())


def write_json(path, value):
    path.write_text(json.dumps(value, sort_keys=True) + "\n")


def validate_ids(identifiers):
    if (not identifiers or any(not isinstance(test, str) or not IDENTIFIER.fullmatch(test)
                               or test.split("/")[0] not in TARGETS for test in identifiers)
            or len(set(identifiers)) != len(identifiers)):
        raise ValueError("Expected unique enabled XCTest methods from the application's test targets")
    return identifiers


def discover(inventory):
    if inventory["errors"] or len(inventory["values"]) != 1:
        raise ValueError("Expected a clean enumeration for one configuration on one device")
    ids = validate_ids([test["identifier"] for test in inventory["values"][0]["enabledTests"]])
    if {test.split("/")[0] for test in ids} != TARGETS:
        raise ValueError("Xcode did not discover both app-hosted and UI tests")
    return ids


def plan_tests(identifiers, weights):
    def cost(test):
        return weights.get(test, 35.0 if test.startswith("GameJournalUITests/") else 1.0)
    bins = [[] for _ in range(SHARDS)]
    loads = [0.0] * SHARDS
    for test in sorted(validate_ids(identifiers), key=lambda t: (-cost(t), t)):
        shard = min(range(SHARDS), key=lambda i: (loads[i], len(bins[i]), i))
        bins[shard].append(test)
        loads[shard] += cost(test)
    if any(not group for group in bins):
        raise ValueError("Not enough tests to populate every shard")
    return bins, loads


def plan(inventory, bundle):
    weights = dict(line.split("\t") for line in (ROOT / "Tests/IOSUITestDurations.tsv").read_text().splitlines()
                   if line and not line.startswith("#"))
    bins, loads = plan_tests(discover(read_json(inventory)), {k: float(v) for k, v in weights.items()})
    write_json(bundle / "plan.json", {"build": uuid.uuid4().hex, "shards": bins})
    for shard, (tests, seconds) in enumerate(zip(bins, loads), 1):
        print(f"Shard {shard}: {len(tests)} tests, about {seconds:.0f} seconds of test work")
        (bundle / f"shard-{shard}.txt").write_text("\n".join(tests) + "\n")


def executed_ids(results):
    ids = []
    def visit(nodes):
        for node in nodes:
            if node["nodeType"] == "Test Case":
                url = node["nodeIdentifierURL"]
                if not url.startswith("test://com.apple.xcode/"):
                    raise ValueError("Unrecognized XCTest result identifier")
                ids.append("/".join(url.split("/")[-3:]))
            else:
                visit(node.get("children", []))
    visit(results["testNodes"])
    return validate_ids(ids)


def export(bundle, shard, report):
    manifest = read_json(bundle / "plan.json")
    assigned = manifest["shards"][shard - 1]
    if (bundle / f"shard-{shard}.txt").read_text().splitlines() != assigned:
        raise ValueError("Shard selection does not match the build manifest")
    summary = read_json(report / "summary.json")
    count = summary["totalTestCount"]
    observed = executed_ids(read_json(report / "executed-tests.json"))
    if (count != len(assigned) or set(observed) != {test.removesuffix("()") for test in assigned}
            or summary["failedTests"] or not summary["passedTests"]):
        raise ValueError(f"Shard {shard}: executed test results did not match the {len(assigned)} assigned tests (reported {count})")
    recorded_root = Path((bundle / "source-root.txt").read_text().strip())
    files = application_lines(read_json(report / "coverage.json"), ROOT, recorded_root)
    result = report / "TestResults.xcresult"
    archived = archive_paths(result, files, ROOT, recorded_root)
    rows = {str(source.relative_to(ROOT)): archive_lines(
        read_archive(result, archived[source]), source, len(source.read_text().splitlines()))
        for source in files}
    write_json(report / "shard-coverage.json", {
        "build": manifest["build"],
        "commit": (bundle / "commit.txt").read_text().strip(),
        "shard": shard,
        "tests": assigned,
        "lines": rows,
    })


def merge_reports(manifest, reports, commit, lengths, root):
    bins = manifest["shards"]
    if len(bins) != SHARDS or any(not tests for tests in bins) or len(reports) != SHARDS:
        raise ValueError("Expected three nonempty shards and three coverage reports")
    validate_ids([test for tests in bins for test in tests])
    expected = {str(path.relative_to(root)): path for path in lengths}
    combined = {path: {} for path in lengths}
    for shard, (tests, report) in enumerate(zip(bins, reports), 1):
        if (report["build"], report["commit"], report["shard"], report["tests"]) != (
                manifest["build"], commit, shard, tests):
            raise ValueError(f"Shard {shard}: result does not match the queued build and test plan")
        if set(report["lines"]) != set(expected):
            raise ValueError(f"Shard {shard}: missing or unexpected Swift coverage files")
        for name, rows in report["lines"].items():
            path = expected[name]
            lines = {}
            for number, hit in rows.items():
                if (not re.fullmatch(r"[1-9][0-9]*", number) or int(number) > lengths[path]
                        or type(hit) is not bool):
                    raise ValueError(f"Shard {shard}: invalid coverage line in {name}")
                lines[int(number)] = hit
            if not lines:
                raise ValueError(f"Shard {shard}: no executable lines in {name}")
            union_into(combined[path], lines)
    return combined


def gate(inputs, results, commit):
    if (inputs / "commit.txt").read_text().strip() != commit:
        raise ValueError("Foundation coverage and test plan do not match the queued commit")
    manifest = read_json(inputs / "plan.json")
    expected = {f"ledger-shard-coverage-{i}" for i in range(1, SHARDS + 1)}
    if {path.name for path in results.iterdir()} != expected:
        raise ValueError("Missing or unexpected test shard artifacts")
    reports = [read_json(results / f"ledger-shard-coverage-{i}" / "shard-coverage.json")
               for i in range(1, SHARDS + 1)]
    lengths = {path: len(path.read_text().splitlines()) for path in (ROOT / "GameJournal").rglob("*.swift")}
    combined = merge_reports(manifest, reports, commit, lengths, ROOT)
    recorded_root = Path((inputs / "source-root.txt").read_text().strip())
    native = native_lines([inputs / "model-tests.lcov", inputs / "store-tests.lcov"],
                          lengths, ROOT, recorded_root)
    ios_hits = sum(sum(lines.values()) for lines in combined.values())
    ios_total = sum(len(lines) for lines in combined.values())
    for source, lines in native.items():
        union_into(combined[source], lines)
    counts = {path: (sum(lines.values()), len(lines)) for path, lines in combined.items()}
    added = sum(hit for hit, _ in counts.values()) - ios_hits
    test_count = sum(len(tests) for tests in manifest["shards"])
    message, status = coverage_summary(counts, ROOT, [
        f"{test_count} XCTest cases accounted for across all three shards.",
        f"iOS only (unique source lines): {ios_hits}/{ios_total} ({ios_hits / ios_total:.2%}).",
        f"Fast Swift covered {added} additional application source lines.",
        "",
    ])
    print(message, end="")
    return status


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    plan_parser = commands.add_parser("plan")
    plan_parser.add_argument("inventory", type=Path)
    plan_parser.add_argument("bundle", type=Path)
    export_parser = commands.add_parser("export")
    export_parser.add_argument("bundle", type=Path)
    export_parser.add_argument("shard", type=int, choices=range(1, SHARDS + 1))
    export_parser.add_argument("report", type=Path)
    gate_parser = commands.add_parser("gate")
    gate_parser.add_argument("inputs", type=Path)
    gate_parser.add_argument("results", type=Path)
    gate_parser.add_argument("commit")
    args = parser.parse_args()
    try:
        if args.command == "plan":
            plan(args.inventory, args.bundle)
        elif args.command == "export":
            export(args.bundle, args.shard, args.report)
        else:
            return gate(args.inputs, args.results, args.commit)
        return 0
    except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError) as error:
        print(f"FAIL: iOS test shard validation: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
