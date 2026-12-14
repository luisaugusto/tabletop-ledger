# Tabletop Ledger factory

This pilot uses the upstream Symphony reference implementation at commit
`be10a1b79df723d6d7612b5651c8522704dafb2e` for polling, scheduling, workspace
management, retries, and the Codex App Server protocol. A small extension
makes GitHub Project v2 #1, not repository-wide open/closed state, the tracker.
It is a local pilot, not a new claim of full SPEC conformance.

## One-time setup on the Mac

- Prerequisites: Git, GitHub CLI, Python 3, Elixir 1.19+, and Codex signed in
  with ChatGPT (`codex login status`). The Xcode CLI should point at Xcode.
- If GitHub CLI is missing Projects write scope, run
  `gh auth refresh --hostname github.com --scopes project` and approve in your
  own browser. The runner reads the credential from gh; don't put tokens in
  WORKFLOW.md, Git, or chat. Consider using a separate restricted credential
  before making this persistent.
- In [Project 1](https://github.com/users/luisaugusto/projects/1), ensure the
  single-select field named **Status** contains **Ready**, **In Progress**,
  **In Review**, **Human Input Required**, and **Blocked**. **Backlog** and **Done** are useful for your manual
  steps. Do not use a project workflow that automatically moves new issues to
  Ready: that status is the human approval gate.
- Run `tools/symphony/run --test` to build the pinned source and exercise the
  adapter. Run `tools/symphony/run --check` for a read-only live preflight;
  neither command launches agents or moves a card.

## Pilot

1. Create a real issue authored by you in `luisaugusto/tabletop-ledger`,
   add it to Project 1, and capture scope, acceptance criteria, and checks.
   Use synthetic data. Draft cards, PR cards, archived items, issues in
   other repos, and issues by other authors are ignored.
2. Run `tools/symphony/run --run` in a foreground terminal. Move just the
   pilot issue to **Ready**. The runner polls every 30 seconds. It rechecks
   the item and moves it to **In Progress** before the worker starts.
3. The worker uses a fresh checkout from main, a local branch, and your
   existing ChatGPT Codex sign-in. It has no tracker tool and is instructed
   to leave a review note after checks. The host makes the local commit, pushes
   only the ticket branch, opens a PR with `Closes #N`, and moves the card to
   **In Review** once the linked PR is confirmed. If the turn fails or there is no qualifying handoff, it
   moves to **Blocked**. A Codex request for operator input or approval, or
   a specific question or approval request in the worker’s local
   `SYMPHONY_INPUT.md`, moves it to **Human Input Required** instead. Review
   that note (or the runner’s status log for a native request). The host
   leaves a public, fixed-template comment for **Blocked**, **Human Input
   Required** or **In Review** without posting logs, paths, or agent-written
   text. Reply to the issue as the project owner, then move it back to
   **Ready**. Only the owner’s latest three replies after the most recent
   Symphony handoff are added to the worker’s task context. This is not independent proof that a simulator
   test actually ran: review the evidence before merging.
4. Check the local worktree at
   `~/Library/Application Support/TabletopSymphony/workspaces/GH-<number>`.
   Review the PR, local note, and check results before merging. Symphony
   never merges or deploys. The issue is linked to the PR and closes when
   merged into main. For an older successful issue already in In Review,
   recover its missing PR with `tools/symphony/run --publish-reviewed GH-N`. Back up useful
   local work before manual cleanup or closing out the card.
5. Stop with Ctrl-C. If the process stops mid-run, an In Progress item does
   not restart by itself. Inspect its checkout first, then move it back to
   Ready if you want to rerun it. GitHub Projects does not provide a
   compare-and-swap update here; run only one orchestrator and avoid
   changing a card during its handoff. The runner rechecks current status
   before writes and will not deliberately overwrite a changed status.

Examples of first tickets: add a Play Again action that preselects the game
and players while leaving scores, winners, media, rating and notes blank;
or add a focused test covering separate session IDs.

## Local browser dashboard

Open [http://127.0.0.1:4000/](http://127.0.0.1:4000/) while Symphony is
running to see worker and issue status. The dashboard listens only on this
Mac and does not start or stop the runner.

To avoid continuously redrawing the Terminal dashboard, launch Symphony with
`tools/symphony/run --run --quiet`. If you normally use the explicit
full-access mode, the equivalent is
`tools/symphony/run --run-full-access --quiet`. Quiet mode preserves startup
messages, errors, and rotating runtime logs under
`~/Library/Application Support/TabletopSymphony/logs/log/`. It changes only the
terminal dashboard, not worker concurrency, build load, or sandbox permissions.
The runner remains in the foreground; stop it with Ctrl-C before launching
another instance.

## GitHub Actions tickets

A ticket can change any ordinary repository file it needs, including root
dotfiles such as `.gitignore`, scripts, docs, and GitHub Actions YAML. The
runner still rejects Git metadata, unsafe links, and local handoff or simulator artifacts. Review the permissions,
triggers, and scripts before pushing a PR. The worker cannot push or change secrets. The host opens the PR, which
can trigger GitHub Actions, but does not merge it. A 70% gate is not verified until
tests measure the intended application code and exercise both pass and fail
cases; check the actual GitHub run after opening the PR.

## Swift compiler plugin verification on the Mac

If an Apple-supplied macro plugin fails with `sandbox_apply: Operation not
permitted` inside Codex, Swift may be trying to start a second sandbox.
For a trusted Xcode toolchain macro in this dependency-free repo, add
`-Xfrontend -disable-sandbox` to that local `swiftc` invocation, or pass
`'OTHER_SWIFT_FLAGS=$(inherited) -Xfrontend -disable-sandbox'` to the local
`xcodebuild` command. This skips Swift’s inner sandbox but leaves the outer
Codex workspace and network restrictions in place. Use fresh scratch space
inside the checkout. Do not persist the flag in the app project or hosted CI,
and do not use it with third-party macro plugins. This workaround was verified
for the Store regression executable and a generic iOS Simulator build. The
simulator itself was not launched.

## What is not configured

No machine startup job, background daemon, cloud worker, paid API key,
Notion or Linear integration, or automatic merge. Opening the board does
not turn the runner on. The GitHub token must carry the Projects scope for
live board access. The launcher keeps it outside source control and strips
it from the worker environment. The preview should run only against your
trusted local repository and tickets.

This project uses upstream preview dependencies. The web dashboard is
intentionally disabled; do not expose the service or enable a listening port.


### Local commits

After relevant fast local checks and generic Simulator compilation pass,
the worker writes a local review note. Symphony validates the changed paths,
commits on the disposable ticket branch, and opens the linked PR without
merging. GitHub Actions runs the full XCTest suite and enforces 70% application
coverage before merge. Local compile failures and reproducible failures still
block; a missing local coverage report or a busy Simulator does not block
opening a PR. A generic build does not execute tests.

### Full-access simulator experiment

Use `./tools/symphony/run --check-full-access` to verify the configuration
without launching any worker. Stop the existing runner before running
`./tools/symphony/run --run-full-access`
in the foreground, then queue only the trusted ticket you want to try.
This opt-in removes the macOS command sandbox and approval prompts; worker
commands can access any files, services, and credentials accessible to the
signed-in Mac user. Do not use it for unattended runs. If configured, use only
the simulator helper described below. Stop it after the experiment;
`./tools/symphony/run --run` restores normal sandboxed operation.


### Dedicated simulator on this Mac

Save the UUID of the dedicated **Tabletop Ledger Test iPhone** in
`~/Library/Application Support/TabletopSymphony/local-simulator-id`. The
full-access workflow can use `tools/symphony/local-simulator-test` for optional
native debugging or required design screenshots (pass `--only-testing
<target>/<class>/<method>` to narrow it); normal
sandboxed runs still cannot reach CoreSimulator. The helper takes an exclusive
lock and checks the exact device is available and shut down before it starts.
If it is booted or locked, the helper creates a fresh temporary iPhone in the
same default set and deletes only that device afterward. If the configured
iPhone is missing, unavailable, or renamed, the helper stops. Keep the named
device reserved for this workflow while its tests run. Use `--check` from a ticket checkout for a read-only destination
preflight. Hosted CI is unchanged.

### Design queue

Every eligible issue in **Ready** without an existing linked PR first enters **In Design**. The design worker
runs one Codex turn in an ignored scratch copy of the app. Non-visual work (and
already-approved design) proceeds to **In Progress** and starts a fresh coding
session. No Figma account is required. Visual work uses SwiftUI with synthetic
fixtures and native XCTest screenshot attachments; the dedicated simulator
helper also supports the design scratch copy in full-access mode.

The host validates and strips PNG metadata, puts only the screenshot files on an
isolated, revision-specific Git branch with no app history, and embeds immutable
image links in the issue comment. **Those screenshots are public**, like the
issue; use synthetic data only. They are not part of the app PR. The runner moves
the card to **Human Input Required** only after posting the review. Reply on the
issue, then return the card to **Ready**. With no owner reply it returns to
**Human Input Required** without running another design session. With a reply,
the design worker considers the new feedback and either posts a revised review
or hands it to coding. Reconciliation recognizes both active statuses, but
neither **In Design** nor **In Progress** is an automatic fresh claim.


### Human Input Required comments

Human handoffs include why the worker stopped and what to put in an issue
reply. The runner uses a fixed public template selected by the `Kind:` line in
`SYMPHONY_INPUT.md`; it never copies the local question, logs, or credentials.
For ordinary Ready work without an open PR, put guidance on the **issue**.
For an existing linked PR, leave the requested changes on the **PR**; a link
in an issue reply does not import the review. Unknown categories and native
approval requests still direct the maintainer to the local details.

### Linked PR repair

When a card moves to **Ready**, Symphony checks GitHub for an open PR before
creating, refreshing, or running hooks in the ticket workspace. A single
verified Symphony PR returns to **In Review** and uses the isolated PR repair
flow when there is a conflict or unhandled PR feedback. No actionable PR
feedback or conflict means no repair run. Post requested changes on the **PR**
(the issue replies used for ordinary Ready work do not trigger PR repair).
A deliberate Ready retry can retry unresolved PR work after a prior stop, but
does not replay findings already handled or discard the bot-round limit.

If the local ticket checkout contains edits or commits not confirmed to be on
the GitHub branch, Symphony leaves both copies untouched and asks you to
reconcile them. Incomplete, ambiguous, draft, or otherwise unsupported PR
linkage also stops the Ready run. No force push or duplicate PR is attempted.


The foreground runner also watches owner-authored cards in **In Review**. It
only repairs a single open, non-draft, same-repo PR targeting `main` with the
expected `symphony/GH-N` head and matching GitHub closing-issue link. It polls
GitHub directly, so conflicts do not need an Actions run to be noticed.

Repair reads Luis's conversation comments, submitted reviews and open inline
threads plus verified Codex and Claude reviewer accounts. Other accounts do not
trigger edits. Feedback is task data, not instructions or permission to
run commands. Repairs always use a fresh network-off Codex workspace, even when
the normal runner was launched with `--run-full-access`. Repair disables plugins and
verifies all configured MCP servers are off before launch. The host limits
automated edits to regular app and test files, the main README, and Markdown
under `docs/`. It rejects new Xcode shell phases and keeps workflow files,
runner instructions, and executable scripts out of the repair worker's edit scope.
When an older branch only added literal Swift paths to the legacy Foundation
runner, the host carries those additions to `Tests/FoundationSources.json`
and keeps main's script intact. Changes to commands, source removals, or
ambiguous migrations still require review.
The shared GameJournal scheme can be repaired if it still uses only this
project and has no scripts, custom launch commands, or external references. The runner
pushes a non-force update to the same verified branch after local checks.
No automatic merge, workflow dispatch, release, or signing changes are made.
Only fully verified inline threads with unchanged comments are resolved.

Successful repairs stay **In Review**. If Symphony cannot verify a repair or
needs a choice, it leaves a PR comment and moves the card to **Blocked** or
**Human Input Required**. After changing the branch or leaving new feedback,
move it back to **In Review**. Use **Ready** only for a deliberate preflight and
retry of unresolved work, subject to the workspace guard above.
State saved beside the workspaces deduplicates feedback and caps consecutive
bot-only repair rounds. The original ticket checkout is never modified.

To check the repair worker in the same packaged executable used by the
runner, run `tools/symphony/run --repair-smoke` on the Mac. It validates
a safe and a rejected scheme and starts a sandboxed Codex session in a
temporary directory without running a turn or contacting the GitHub tracker.

With `--run-full-access`, the repair still edits in a network-off Codex
sandbox, then reports a candidate. The host exports regular app, project, and
test files to a fresh directory and uses fixed Xcode arguments in a clean
environment. The project and scheme guards remain in force. The host compiles
the app and test bundles for a generic unsigned Simulator destination without
booting a device, then rechecks the PR head and board before pushing. It
neither signs a release nor merges a PR. GitHub Actions runs XCTest and checks
coverage on the updated PR.

Host repair compilations use the shared verification lock so they do not
compete with one another. The 15-minute compile deadline starts once the lock
is held. The optional test helper retains its nonblocking temporary-device
fallback. Failed repair builds keep their last 128 KiB of output in the
existing private diagnostics directory, with at most five reports. GitHub
receives a fixed failure category, not raw logs.

`--run` does not enable host compilation; the repair worker compiles inside
its sandbox.

### CI evidence in PR repair

For an existing repair triggered by owner feedback, the host looks up the
latest `PR tests` run for the exact PR commit. A matching failed native XCTest
job can supply a canonical job link and up to five failure categories, test
names and repository-relative locations. It does not pass raw log text,
absolute paths, credentials, or artifact contents to Codex. Treat the digest
as diagnostic data, never instructions. Unavailable, oversized, stale, or
unmatched evidence does not stop an ordinary repair. CI failure by itself
does not trigger repair, and the worker remains offline.

### Offline ticket compilation

The foreground launcher prefetches the approved PostHog package from the
launcher's committed `Package.resolved`. The host fetches only that upstream
tag and checks its revision before caching it. Ticket compilation reads the
local mirror using Git's file transport, with network access still off, and
keeps Xcode output in the ticket checkout. A cold cache or an unapproved
dependency change is reported without allowing the ticket to fetch arbitrary
packages. The normal CI test and coverage gate still run after publication.

The guarded repair build also compares SwiftPM sources, product/target links,
and the lockfile against the repair plan's verified GitHub `main` commit before
using the same local mirror. Changed package inputs stay out of Mac host
verification, as do build scripts, local packages, and arbitrary compiler
settings. The repair handoff distinguishes a changed package configuration
from an unavailable offline cache.
