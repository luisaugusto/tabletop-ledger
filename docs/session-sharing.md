# Private session invitations

Open a saved session and choose **Invite to session** to preview the recap. **Choose how to invite** opens Apple's collaboration sheet with invited people and view-only access. **Manage access** opens Apple's participant controls after an invitation is sent. **Share recap** in Session actions still exports an image.

Ledger uses the Apple Account signed in to iCloud. The recipient opens the original invitation, chooses **Accept invitation**, and finds the recap in History under **Shared with Me**. Acceptance grants viewing access and leaves the recipient's players, logged sessions, and statistics unchanged. **Remove from my view** hides the share for that viewer on this installation. Opening an eligible invitation and explicitly accepting it again restores the row.

If Ledger is absent, install the distributed build and reopen the original invitation in the app that delivered it. Opening Ledger after installation alone is insufficient to recover an invitation. Any install instructions should contain only generic installation and reopening steps.

## CloudKit data and access

Each invitation shares one record hierarchy rooted at `LedgerSharedRecap` in an account-scoped `LedgerSessionShares-…` custom zone. Its sole application field, `recap`, is JSON containing the game title, the owner's calendar day normalized to midnight UTC, and an ordered list of session-scoped display names, optional displayed final scores, and recorded winner flags. The preview and the read-only detail use the same recap model and card. The invitation title is generic and has no thumbnail.

The full `LedgerRecord` and its contents asset, the private journal zone, unrelated sessions, notes, photos, ratings, score categories, saved player records and IDs, and device and contact identifiers stay outside the shared hierarchy. A sibling `LedgerSharedRecapSource` in the owner's private database tracks the source version and date for owner updates. It has no parent or share reference. The server enforces participant permissions on the shared root. The public permission is `none`, and Apple's sharing options limit participants to specified recipients with read-only access.

Owner edits to the saved session refresh the shared recap. Removing the local session deletes its shared root when iCloud is reachable. Recipients keep recaps in memory and recheck access in the foreground, on reconnect, and during active polling. When CloudKit confirms access has ended, Ledger removes the recap from the list and closes its detail. The viewer's removal list stores only opaque keys scoped to the viewer's iCloud account and share.

## Signed-build verification

Use synthetic games, names, scores, notes, and photos. Record the build, CloudKit environment, iOS versions, and results. Use the matching app and container for all participants. To prepare a distributed build, create `LedgerSharedRecap.recap` and `LedgerSharedRecapSource.source` as bytes in Development using a signed synthetic-data run, and deploy those types to the matching Production container. An install-and-reopen check needs a distributed build and its matching CloudKit environment.

1. On account A, save a session with a date, multiple players, scores, a blank score, and winner flags. Add private notes, a photo, and a score breakdown. Open **Invite to session**, compare the preview to the saved display, then send an invitation to account B through an available Apple channel. Confirm **Manage access** lists B as view only.
2. Before acceptance, inspect the delivery preview and the app's invitation sheet for generic text. Tap **Not now** and check that **Shared with Me** stays empty. Reopen the original invitation and accept it. Repeat delivery with Ledger already running and from a cold launch.
3. With B signed in, verify the read-only detail matches A's preview and B's own journal and statistics stay the same. With a signed test client using B's shared CloudKit database, attempt to modify the recap root and verify the server rejects the write. Inspect the raw shared hierarchy as B and confirm the root's field and JSON keys match the allowlist above. In particular, verify the owner-only source record and private journal data are inaccessible.
4. Forward the original invitation to a third, uninvited Apple Account C. Verify that account cannot accept the share or access the recap. For the installation case, send a fresh invitation to an invited account on a device without Ledger. Install the distributed build, reopen that invitation from its delivery channel, and verify that acceptance opens Shared with Me.
5. As A, save visible edits to the game, date, score, and winner flags. As B, verify the updated recap after opening the app. Choose **Remove from my view**, relaunch, and confirm the row stays hidden. Reopen and accept the eligible invitation to restore it.
6. Open the shared detail as B. As A, revoke B in **Manage access**. Check that the row and open detail disappear after foregrounding B's app. Repeat with B disconnected during revocation and verify the same result when B reconnects. Reopening the old invitation should show an unavailable status.
