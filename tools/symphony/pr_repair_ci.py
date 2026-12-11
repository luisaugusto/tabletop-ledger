"""Collect a small, structured digest of XCTest failures on the exact PR head."""
import json
import os
import re
import signal
import sys
from urllib.error import HTTPError
from urllib.parse import urlencode, urlsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener

REPO = "luisaugusto/tabletop-ledger"
API = f"https://api.github.com/repos/{REPO}/"
WORKFLOW = ".github/workflows/pr-tests.yml"
JOB = "Tests and 70% app coverage"
MAX_LOG = 4 * 1024 * 1024

class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None

def get(url, limit, token=None):
    headers = {"User-Agent": "tabletop-symphony", "Accept-Encoding": "identity"}
    if token:
        headers["Authorization"] = f"Bearer {token}"
    with build_opener(NoRedirect()).open(Request(url, headers=headers), timeout=3) as response:
        data = response.read(limit + 1)
        if len(data) > limit:
            raise ValueError("response too large")
        return data

def logs(path, token):
    try:
        return get(API + path, MAX_LOG, token)
    except HTTPError as error:
        if error.code != 302:
            raise
        location = error.headers.get("Location", "")
        url = urlsplit(location)
        host = url.hostname or ""
        if (url.scheme != "https" or url.username or url.password or url.port not in (None, 443)
                or not (host.endswith(".actions.githubusercontent.com")
                        or host.endswith(".blob.core.windows.net"))):
            raise ValueError("unrecognized log host")
        # Signed storage URL is used once, without the GitHub credential.
        return get(location, MAX_LOG)

DIAGNOSTIC = re.compile(
    r"(/[^\r\n]*?)/(Tests/(?:iOS|iOSUI)/[A-Za-z0-9_]{1,64}\.swift):([1-9][0-9]{0,4}): error: "
    r"-\[GameJournal(?:UI)?Tests\.([A-Za-z][A-Za-z0-9_]{0,55}) (test[A-Za-z0-9_]{1,92})\] : (.+)$"
)
CATEGORIES = ("XCTAssertEqual", "XCTAssertTrue", "XCTAssertFalse", "XCTAssertNotNil",
              "XCTUnwrap", "Failed to get matching snapshots", "Timed out")

def summarize(raw):
    failures = []
    for line in raw.decode("utf-8", "replace").splitlines():
        if len(line) > 4096:
            continue
        match = DIAGNOSTIC.search(line)
        if match:
            _, path, number, suite, test, detail = match.groups()
            category = next((item for item in CATEGORIES if detail.startswith(item)), "XCTest failure")
            entry = {"source": path, "line": int(number), "test": f"{suite}.{test}", "category": category}
            if entry not in failures:
                failures.append(entry)
            if len(failures) == 5:
                break
    return failures

def valid_id(value):
    return type(value) is int and 0 < value < 10**18

def collect(pr, sha, token, request=get, fetch_logs=logs):
    if not valid_id(pr) or not re.fullmatch(r"[0-9a-f]{40}", sha) or not token:
        return []
    def api(path):
        return json.loads(request(API + path, 256 * 1024, token))
    query = urlencode({"event": "pull_request", "head_sha": sha, "per_page": 5})
    runs = api("actions/workflows/pr-tests.yml/runs?" + query).get("workflow_runs", [])
    if not runs:
        return []
    run = runs[0]  # Never fall back to an older failed run when the latest succeeds or queues.
    run_id, attempt = run.get("id"), run.get("run_attempt")
    if not (valid_id(run_id) and valid_id(attempt) and run.get("head_sha") == sha
            and run.get("event") == "pull_request" and run.get("path") == WORKFLOW
            and run.get("status") == "completed" and run.get("conclusion") == "failure"
            and run.get("head_repository", {}).get("full_name") == REPO
            and [p.get("number") for p in run.get("pull_requests", [])] == [pr]):
        return []
    jobs = api(f"actions/runs/{run_id}/attempts/{attempt}/jobs?per_page=10")
    matches = [job for job in jobs.get("jobs", []) if job.get("name") == JOB]
    if len(matches) != 1:
        return []
    job = matches[0]
    job_id = job.get("id")
    if not (valid_id(job_id) and job.get("run_id") == run_id and job.get("head_sha") == sha
            and job.get("status") == "completed" and job.get("conclusion") == "failure"):
        return []
    try:
        failures = summarize(fetch_logs(f"actions/jobs/{job_id}/logs", token))
    except (OSError, ValueError):
        failures = []
    return [{"check": JOB, "job": f"https://github.com/{REPO}/actions/runs/{run_id}/job/{job_id}",
             "failures": failures}]

if __name__ == "__main__":
    signal.alarm(12)
    try:
        print(json.dumps(collect(int(sys.argv[1]), sys.argv[2], os.environ.get("TABLETOP_PROJECT_TOKEN"))))
    except (OSError, ValueError, TypeError, KeyError, AttributeError):
        print("[]")
