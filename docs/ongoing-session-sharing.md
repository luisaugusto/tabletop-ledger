# Ongoing session sharing in Ledger Preview

**The prototype is ready for a signed experiment. Delivery after one acceptance remains unverified.** Keep [explicit per-session invitations](session-sharing.md) as the product behavior. An accepted share of one saved session grants no assumed access to another session.

## What the prototype tests

The alternative is one private, zone-wide `CKShare` per guest. The host creates a fresh, empty zone for each invitation. If CloudKit exposes later records through the already accepted share, the guest can build an inbox locally by reading the shared database. This path needs no Ledger server. The experiment must establish that CloudKit actually does this for separate accounts, including when the app was closed.

| Question | Evidence so far |
| --- | --- |
| Can the app display a later sample, replace a score and drop rows? | Yes in the in-memory Simulator fixture. Both tabs use the same synthetic source. |
| Can a guest accept once, then fetch later records and edits? | Pending signed A/B test. |
| Does CloudKit deny guest writes and uninvited reads, isolate audiences and enforce removals? | Pending signed A/B/C test. Local record and participant validation alone cannot prove server enforcement. |
| Will someone get an alert while the app is closed? | No alert or subscription is implemented. A CloudKit change hint could prompt a fetch. It would not confirm access, delivery or a user-visible notification. |

There is no automatic sharing, stats credit, contact lookup or integration with saved sessions or sharing connections. Authorization of an account happens separately from sending its link. A guest can decline, accept ongoing view-only access or leave. The host explicitly adds each sample, can correct or remove it, and can revoke the entire feed. Changing audience requires a new invitation and zone.

## Entry points

- On a **signed Ledger Preview** build, open **Me → Settings → Preview recap feeds**. Use **Hosting** for the sender and **Inbox** for the guest. Opening a feed link from a cold or warm launch uses the same panel. Ordinary session invitations still use the session dialog.
- For an **unsigned Debug Simulator** walkthrough, run `GameJournalUITests/ProfileUITests/testPreviewRecapFeed` in the GameJournal scheme. To explore manually, launch Debug on Simulator with `TABLETOP_LEDGER_TEST_JOURNAL=empty` and `TABLETOP_LEDGER_TEST_FEED=1`, then open the same Settings entry. Hosting and Inbox start with the two perspectives of one accepted sample feed. To try consent, revoke that feed, choose **New private feed**, enter `guest@example.invalid` and tap **Authorize guest → Open sample link**. Try **Not now**, reopen from Hosting and accept. Relaunch to reset. No live container or email delivery is used.
- `GameJournalTests/PreviewFeedTests` exercises the Preview gate, private zone and participant restrictions, in-memory CloudKit record fields, snapshot replacement and invalidation on account changes. These checks and the walkthrough passed on an unsigned iPhone 17 Pro Simulator with iOS 27.2 and Xcode 27.2.

## Preview-only setup for the owner and testers

1. Use separate test Apple Accounts A (host) and B (guest) on physical devices. Reserve C for the negative and second-audience checks. Use only synthetic journals. Keep Contacts off. Private journal sync is unnecessary.
2. Use the same signed **Ledger Preview** revision and CloudKit environment on each device. The Preview bundle is `app.luis.GameJournal.preview`, and its CloudKit capability and `JournalCloudContainer` must both select `iCloud.app.luis.GameJournal.preview`. The build selects `LEDGER_PREVIEW_FEED` from the bundle ID. The live entry also checks the bundle/container pair at runtime. The ordinary Release app excludes the prototype.
3. Prefer the **Development environment of the Preview container**. The one new record type is `LedgerPreviewRecap`, with String fields `game` and `day` (YYYY-MM-DD), and Int64 fields `fern` and `moss`. Prepare it in Preview only or materialize it with a signed development sample write. The share is a system record. No query index or additional backend is required. If using an existing internal Ledger Preview TestFlight build, the same schema must already be available in the Preview container’s distribution environment. Stay on Development otherwise. No production app schema, distribution or TestFlight changes are part of this work.

## Raw records and refresh behavior

The zone name starts with `LedgerPreviewFeed-` and contains a fresh UUID and a participant digest salted by that UUID. The first eight UUID characters identify the feed on screen. The host resolves the explicitly entered test address through CloudKit. The app does not save it in recap fields or the journal. Apple manages participant identity and invitation URLs as share metadata. Public permission is off. Only the original single private read-only participant is eligible. The host waits for acceptance before posting. Each update rechecks the share and includes its change tag in the atomic write.

A full refresh enumerates dedicated zones, checks the share, reads every page of zone changes from a nil token with all fields, and checks the account again. The only application records allowed are `grove` (Lantern Grove) and `harbor` (Harbor Lights), with fixed sample values and one allowed score correction. Unexpected types, parents, fields and values fail validation. **Record fields** shows the validated projection. Verify the underlying records separately during the signed test.

Opening the panel, foregrounding it, reconnecting while it is open or tapping **Refresh** requests a new snapshot. There is no polling or background delivery guarantee. The app keeps rows in memory, clears them when offline, on verification failure, account change, backgrounding or dismissal, and never queues writes for later. A successful refresh replaces the list, including removal of missing zones and rows. Check **Last refresh** before treating an empty list as evidence. If a write is interrupted, refresh before retrying because the server might have applied it.

## Signed-device checklist

Record the revision, build, OS versions, Preview environment, feed codes, refresh times, pass/fail and any repeat invitation prompts. Keep actual emails, account IDs, URLs and raw metadata out of reports and screenshots. Every item below is **unverified**.

1. **Control.** In Ledger Preview, use **Invite to session** on one synthetic saved session and accept as B. Create a second session on A. Confirm it does not appear for B until A creates a separate invitation and B accepts it. Keep these records out of the feed.
2. **Consent.** On A choose **Hosting → New private feed**, note the feed code, enter B’s test Apple Account email and choose **Authorize guest**. Use **Send invitation link** for that code. Canceling delivery leaves the grant pending. On B open the link, choose **Not now**, check the inbox, then reopen and choose **Accept feed** once. Refresh A until **Guest accepted** appears for that code. Record a failure if the binding or code changes.
3. **Initial read and raw audit.** A chooses **Share Lantern Grove**. Refresh B. Expect Fern 42 and Moss 38. Inspect the actual zone in A’s private database and B’s shared database using the Preview CloudKit tools or a signed test client with the matching account. Enumerate zone changes with all keys and fetch the zone-wide share by ID. Compare names, types, values, permissions and record counts against the allowlist above. Expect only the system share and the chosen samples. Verify there is no `LedgerRecord`, contents asset, private journal zone, session source, photo, note, saved player, connection or address book data. Confirm the server rejects a B-side sample edit.
4. **Closed-app delivery and correction.** Quit B. On A choose **Share Harbor Lights** for the same code. Reopen B’s panel and refresh without following a link. Check for both records and no additional acceptance. Expect Fern 36 and Moss 39 in Harbor Lights. Choose **Add 5 to Fern** on A. Refresh B and check for 41, a changed winner and no duplicate. Verify History, Me and personal stats are unchanged.
5. **Isolation.** Forward B’s link to uninvited C. Check that C cannot accept, enumerate the zone or fetch its records by ID. Then create a separate feed for C with a different code. After C accepts, share only Lantern Grove there and correct its score. Compare B and C by code and raw record ID. Neither may see the other zone, edits or unshared examples.
6. **Per-session removal.** Keep B’s panel open. Remove Harbor Lights on A. Refresh B and verify both the row and raw record disappear while Lantern Grove and C’s feed survive. Add the sample back explicitly and check whether the original acceptance still works.
7. **Revocation and reconnect.** Revoke B’s feed from A while B has rows visible. Refresh B, verify the cached rows disappear, and retry the link and direct reads. C’s feed must survive. Repeat with a fresh B feed while B is offline. Verify rows hide offline and remain absent after a successful reconnect. Check an account switch cannot restore old rows. Exercise **Leave feed** as C, then clean up remaining test feeds from A.

Only consider an ongoing inbox if the signed results confirm delivery, the raw allowlist, read-only enforcement, isolation, removal and revocation. If any result fails or is uncertain, keep **Invite to session** with a fresh, explicitly accepted share for each session. Do not infer a future grant from an earlier invitation or a saved sharing connection.
