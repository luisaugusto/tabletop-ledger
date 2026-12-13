#!/usr/bin/env python3
"""Summarize iOS CI timings from runner measurements or a completed Actions job."""

import argparse
from datetime import datetime
from html import escape
import json
import os
from pathlib import Path
import subprocess
import sys
import time


def duration(seconds):
    if seconds is None:
        return "Unavailable"
    if seconds < 60:
        return f"{seconds:.2f}".rstrip("0").rstrip(".") + "s"
    minutes, remainder = divmod(round(seconds), 60)
    return f"{minutes}m {remainder:02d}s"


def interval(start, end):
    if start is None or end is None or end < start:
        return None
    return end - start


def elapsed_value(value):
    return value if type(value) in (int, float) and 0 <= value < float("inf") else None


def integer(value):
    return int(value) if value and value.isdecimal() else None


def timestamp(value):
    if not isinstance(value, str):
        return None
    try:
        date = datetime.fromisoformat(value.replace("Z", "+00:00"))
    except ValueError:
        return None
    return date.timestamp() if date.tzinfo is not None else None


def completed_job_summary(job):
    started = timestamp(job.get("started_at"))
    queue_delay = interval(timestamp(job.get("created_at")), started)
    job_elapsed = interval(started, timestamp(job.get("completed_at")))
    upload = next((step for step in job.get("steps") or []
                   if step.get("name") == "Preserve test and coverage reports"
                   and step.get("conclusion") != "skipped"), {})
    upload_elapsed = interval(timestamp(upload.get("started_at")), timestamp(upload.get("completed_at")))
    return "\n".join([
        "| Completed Actions job | Elapsed |",
        "| --- | ---: |",
        f"| Queue delay (created to started) | {duration(queue_delay)} |",
        f"| Job elapsed (started to completed) | {duration(job_elapsed)} |",
        f"| Report artifact upload (Actions step) | {duration(upload_elapsed)} |",
    ])


def report_text(directory, name):
    try:
        return (directory / name).read_text().strip() if directory else ""
    except OSError:
        return ""


def phase_timings(directory):
    timings = {}
    for line in report_text(directory, "ios-timings.tsv").splitlines():
        fields = line.split("\t")
        if len(fields) != 3:
            continue
        phase, seconds, status = fields
        if integer(seconds) is not None and integer(status) is not None:
            timings[phase] = (int(seconds), "success" if status == "0" else f"exit {status}")
    return timings


def xcresult(directory, *kind):
    if directory is None:
        return {}
    bundle = directory / "TestResults.xcresult"
    if not bundle.is_dir():
        return {}
    try:
        result = subprocess.run(
            ["xcrun", "xcresulttool", "get", *kind, "--path", str(bundle)],
            check=True, capture_output=True, text=True, timeout=15,
        )
        report = json.loads(result.stdout)
        return report if isinstance(report, dict) else {}
    except (OSError, ValueError, subprocess.SubprocessError):
        return {}


def code(value):
    # Render case names and toolchain metadata without interpreting Markdown.
    return "<code>" + escape(" ".join(value.split())).replace("|", "&#124;") + "</code>"


def test_nodes(nodes, *types):
    for node in nodes:
        if node["nodeType"] in types:
            yield node
        yield from test_nodes(node.get("children", []), *types)


def test_group(label, node, cases):
    failed = sum(case.get("result") == "Failed" for case in cases)
    skipped = sum(case.get("result") == "Skipped" for case in cases)
    seconds = elapsed_value(node.get("durationInSeconds"))
    elapsed = duration(seconds)
    if seconds is None:
        case_times = [elapsed_value(case.get("durationInSeconds")) for case in cases
                      if case.get("result") != "Skipped"]
        if case_times and None not in case_times:
            elapsed = f"{duration(sum(case_times))} (cases)"
    return f"| {label} {code(node['name'])} | {len(cases)} | {failed} | {skipped} | {elapsed} |"


def case_name(case):
    return code(case.get("nodeIdentifier") or case["name"])


def xctest_summary(report):
    bundles = list(test_nodes(report.get("testNodes", []), "Unit test bundle", "UI test bundle"))
    if not bundles:
        return ["XCTest case timings unavailable. See the iOS step log and any result bundle."]

    lines = [
        "| XCTest bundle or suite | Cases | Failed | Skipped | Duration |",
        "| --- | ---: | ---: | ---: | ---: |",
    ]
    failed_cases = []
    ui_times = []
    for bundle in bundles:
        children = bundle.get("children", [])
        cases = list(test_nodes(children, "Test Case"))
        failed_cases.extend(case for case in cases if case.get("result") == "Failed")
        if bundle["nodeType"] == "Unit test bundle":
            lines.append(test_group("App-hosted", bundle, cases))
            continue
        lines.append(test_group("UI total", bundle, cases))
        for suite in test_nodes(children, "Test Suite"):
            suite_cases = [case for case in suite.get("children", []) if case["nodeType"] == "Test Case"]
            if suite_cases:
                lines.append(test_group("UI suite", suite, suite_cases))
        for case in cases:
            seconds = elapsed_value(case.get("durationInSeconds"))
            if seconds is not None and case.get("result") != "Skipped":
                ui_times.append((seconds, case))

    if ui_times:
        lines += ["", "**Slowest UI cases**", ""]
        for seconds, case in sorted(ui_times, key=lambda item: item[0], reverse=True)[:5]:
            lines.append(f"- {case_name(case)} · {duration(seconds)} · {case.get('result', 'Unknown')}")
    if failed_cases:
        failed = ", ".join(case_name(case) for case in failed_cases[:5])
        lines += ["", f"**Failed cases ({len(failed_cases)})** {failed}"]
    return lines


def runner_summary(directory, env, finished_at):
    phases = phase_timings(directory)
    build = xcresult(directory, "build-results")
    tests = xcresult(directory, "test-results", "tests")
    build_time = interval(elapsed_value(build.get("startTime")), elapsed_value(build.get("endTime")))
    runner_time = interval(integer(env.get("IOS_CI_STARTED_AT")), finished_at)
    upload_outcome = env.get("UPLOAD_OUTCOME")
    upload_time = None
    if upload_outcome in ("success", "failure"):
        upload_time = interval(integer(env.get("UPLOAD_STARTED_AT")), finished_at)
    foundation_outcome = env.get("FOUNDATION_OUTCOME")
    foundation = "Foundation Swift and LCOV"
    if foundation_outcome == "success":
        foundation += " (2 executables)"

    version = report_text(directory, "xcode-version.txt")
    runtime = report_text(directory, "runtime.txt")
    devices = tests.get("devices", [])
    if runtime and devices and devices[0].get("osBuildNumber"):
        runtime += f" ({devices[0]['osBuildNumber']})"
    identity = [env.get("RUNNER_ENVIRONMENT"), env.get("GITHUB_SHA"), version, runtime]
    attempt = f"Attempt {env.get('GITHUB_RUN_ATTEMPT', '?')}"
    lines = ["## iOS CI timing", "", " · ".join([attempt, *(code(value) for value in identity if value)]), ""]
    lines += [
        "Runner steps span the first timing step through the start of this summary. "
        "Use the completed Actions job timestamps for queue delay (created to started) "
        "and full job elapsed (started to completed).",
        "",
        "| Runner phase | Elapsed | Outcome |",
        "| --- | ---: | --- |",
    ]
    rows = [
        ("Runner steps elapsed", runner_time, env.get("CI_JOB_STATUS")),
        (foundation, integer(env.get("FOUNDATION_SECONDS")), foundation_outcome),
        ("iOS test step", integer(env.get("IOS_TESTS_SECONDS")), env.get("IOS_TESTS_OUTCOME")),
        ("Simulator runtime selection and device creation", *phases.get("simulator-setup", (None, None))),
        ("`xcodebuild test` total", *phases.get("xcodebuild", (None, None))),
        ("Xcode build action", build_time, code(build["status"]) if build.get("status") else None),
        ("iOS coverage export", *phases.get("coverage-export", (None, None))),
        ("Combined coverage gate", integer(env.get("COVERAGE_SECONDS")), env.get("COVERAGE_OUTCOME")),
        ("Report artifact upload window", upload_time, upload_outcome),
    ]
    lines.extend(f"| {label} | {duration(seconds)} | {outcome or '—'} |" for label, seconds, outcome in rows)
    lines += ["", "The Xcode command includes the build, Simulator boot and XCTest. "
              "The upload window includes the transitions between Actions steps.", ""]
    for step, label in (("REPORTS_OUTCOME", "Report directory allocation"),
                        ("TOOLCHAIN_OUTCOME", "Xcode version check"),
                        ("CI_REGRESSIONS_OUTCOME", "Python CI regressions")):
        if env.get(step) == "failure":
            lines += [f"**{label} failed.** See that step's log.", ""]
    return "\n".join([*lines, *xctest_summary(tests), ""])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--job-json", action="store_true", help="Read a single Actions job object from stdin")
    args = parser.parse_args()
    if args.job_json:
        print(completed_job_summary(json.load(sys.stdin)))
    else:
        directory = os.environ.get("IOS_TEST_REPORT_DIR")
        print(runner_summary(Path(directory) if directory else None, os.environ, int(time.time())))


if __name__ == "__main__":
    main()
