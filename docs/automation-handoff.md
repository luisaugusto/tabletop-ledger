# Retiring the local Symphony runner

Spectral handles issues and pull requests outside this repository. The old
runner polled GitHub Projects. Removing its files cannot stop a running copy
or change settings on GitHub.

## One-time owner checklist

- Stop the foreground runner with Ctrl-C on its Mac. Disable any local job
  configured to restart it. Check for existing PRs and unpublished changes in
  `~/Library/Application Support/TabletopSymphony/workspaces/` before
  retrying an issue in Spectral or retiring those workspaces.
- Move any old `.symphony-local-ios-*/` test reports out of the checkout
  before staging changes. Git no longer ignores them. Retire the dedicated
  Simulator and local caches only when no other work needs them.
- Polling required no webhook. If a hook or credential was added separately,
  confirm it served only the retired runner before decommissioning it.
  Keep shared GitHub CLI access and credentials used by Spectral and CI.
- Reconcile open issues and linked PRs before retiring old Projects rules
  or labels. The old board used a **Status** field. Preserve labels and
  status values that Spectral or other workflows still use. Leave required
  checks and merge queue settings in place.

## Verify the handoff

On the next same-repository PR, check that Spectral links the original
issue to the PR and reflects its current status. Confirm that **Tests and
70% app coverage** and **Unsigned iOS Simulator build** run for the latest
PR commit and that the PR links to its Simulator download. In the merge
queue, verify that the full test and coverage job runs on the queued commit.
After merge, check the linked issue and PR status in Spectral.

See the [PR and merge queue checks](../Tests/README.md#github-actions-lanes).
