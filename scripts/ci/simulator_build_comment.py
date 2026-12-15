"""Maintain the PR simulator-build link using GitHub metadata, not artifact contents."""

import json
import os
import re
import subprocess

MARKER = "<!-- tabletop-ledger-simulator-build -->"
VERSION = re.compile(r"<!-- simulator-build:([1-9][0-9]*):([1-9][0-9]*) -->")
ARTIFACT = re.compile(r"simulator-pr-([1-9][0-9]*)-([0-9a-f]{40})")
SHA = re.compile(r"[0-9a-f]{40}")
REPO = re.compile(r"[a-zA-Z0-9_.-]+/[a-zA-Z0-9_.-]+")


def api(path, *args):
    result = subprocess.check_output(["gh", "api", path, *args], text=True)
    return json.loads(result) if result else None


def list_items(path, key=None):
    sep = "&" if "?" in path else "?"
    pages = api(f"{path}{sep}per_page=100", "--paginate", "--slurp")
    return [item for page in pages for item in (page[key] if key else page)]


def positive_int(value):
    return type(value) is int and value > 0


def matches_pr(pr, run, repository_id):
    head = pr.get("head") or {}
    return (
        pr.get("state") == "open"
        and (pr.get("base", {}).get("repo") or {}).get("id") == repository_id
        and (head.get("repo") or {}).get("id") == run["head_repository"]["id"]
        and head.get("sha") == run["head_sha"]
        and head.get("ref") == run["head_branch"]
    )


def pick_artifact(artifacts, sha):
    candidates = []
    for artifact in artifacts:
        match = ARTIFACT.fullmatch(artifact.get("name") or "")
        if match and match[2] == sha and artifact.get("expired") is False and positive_int(artifact.get("id")):
            candidates.append((int(match[1]), artifact["id"]))
    # A parallel/test artifact cannot provide PR identity, and multiple matching
    # artifacts are ambiguous rather than an instruction to pick or post both.
    return candidates[0] if len(candidates) == 1 else None


def comment_content(repo, run_id, attempt, artifact_id, sha):
    run_url = f"https://github.com/{repo}/actions/runs/{run_id}"
    return (
        f"{MARKER}\n<!-- simulator-build:{run_id}:{attempt} -->\n"
        "### Unsigned iOS Simulator build\n\n"
        f"[Download the simulator build]({run_url}/artifacts/{artifact_id})"
        f" · [Workflow run]({run_url})\n\n"
        f"Built from PR head `{sha}`. The artifact expires after 14 days. "
        "Requires a signed-in GitHub account with access to this run. "
        "For iOS Simulator on a Mac only; it cannot be installed on an iPhone.\n"
    )


def publish(repo, repository_id, event):
    if not REPO.fullmatch(repo):
        raise ValueError("Invalid GitHub repository.")
    notified = event.get("workflow_run") or {}
    run_id = notified.get("id")
    attempt = notified.get("run_attempt")
    if event.get("action") != "completed" or not all(map(positive_int, (run_id, attempt, repository_id))):
        return "Not a workflow completion event."
    prefix = f"repos/{repo}"
    run_path = f"{prefix}/actions/runs/{run_id}"
    run = api(run_path)
    if (
        run.get("id") != run_id
        or run.get("run_attempt") != attempt
        or run.get("event") != "pull_request"
        or run.get("status") != "completed"
        or run.get("path") != ".github/workflows/pr-tests.yml"
        or (run.get("repository") or {}).get("id") != repository_id
        or not positive_int((run.get("head_repository") or {}).get("id"))
        or not isinstance(run.get("head_branch"), str)
        or not SHA.fullmatch(run.get("head_sha") or "")
    ):
        return "Not the current completed PR tests run attempt."

    jobs = list_items(f"{run_path}/jobs", "jobs")
    if not any(job.get("name") == "Build and package the unsigned iOS Simulator app" and job.get("conclusion") == "success"
               and any(step.get("name") == "Publish simulator-only artifact" and step.get("conclusion") == "success"
                       for step in (job.get("steps") or [])) for job in jobs):
        return "No successful simulator artifact upload."

    candidate = pick_artifact(list_items(f"{run_path}/artifacts", "artifacts"), run["head_sha"])
    if not candidate:
        return "No unique current simulator artifact."
    number, artifact_id = candidate

    # workflow_run's associated PRs can be empty (including same-repo PRs).
    # Check an association when present, and always verify the live branch/head.
    associated = run.get("pull_requests") or []
    if associated and not any(pr.get("number") == number for pr in associated):
        return "The artifact does not belong to the associated PR."
    pr_path = f"{prefix}/pulls/{number}"
    if not matches_pr(api(pr_path), run, repository_id):
        return "PR closed or its head no longer matches this build."

    comments_path = f"{prefix}/issues/{number}/comments"
    bot_comments = [
        comment for comment in list_items(comments_path)
        if (comment.get("user") or {}).get("login") == "github-actions[bot]"
        and (comment.get("body") or "").startswith(MARKER + "\n")
        and positive_int(comment.get("id"))
    ]
    # Run number is not immutable across workflow changes. The numeric run ID
    # and attempt keep an older completion or rerun from replacing a newer note.
    def comment_version(comment):
        lines = comment["body"].splitlines()
        match = VERSION.fullmatch(lines[1]) if len(lines) > 1 else None
        return (int(match[1]), int(match[2])) if match else (0, 0)

    existing = max(bot_comments, key=comment_version, default=None)
    if existing and comment_version(existing) >= (run_id, attempt):
        return "The PR comment already links this or a newer build."
    if not matches_pr(api(pr_path), run, repository_id):
        return "PR head changed before publishing the link."

    body = comment_content(repo, run_id, attempt, artifact_id, run["head_sha"])
    if existing:
        api(f"{prefix}/issues/comments/{existing['id']}", "--method", "PATCH", "-f", f"body={body}")
    else:
        api(comments_path, "--method", "POST", "-f", f"body={body}")
    return f"Linked the unsigned simulator artifact on PR #{number}."


def main():
    with open(os.environ["GITHUB_EVENT_PATH"], encoding="utf-8") as source:
        print(publish(os.environ["GITHUB_REPOSITORY"], int(os.environ["GITHUB_REPOSITORY_ID"]), json.load(source)))


if __name__ == "__main__":
    main()
