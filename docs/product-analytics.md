# Product analytics and diagnostics

Use the pinned PostHog iOS package in production. No SDK setup or requests occur
before the expanded one-time choice, and old consent is not carried forward.
The choice is reversible under **Me → Settings → Privacy → Share usage analytics**. Declining
does not change how the journal works. No production setup is compiled for
Debug or Simulator builds; the distinct signed Preview bundle also cannot
initialize the production project.

Supported signals:
- PostHog app lifecycle, and named SwiftUI screens (History, Players, Me,
  All Sessions, Session Detail, and Session Editor).
- Successful saves, Play Again opens, explicit draft discards, player adds
  and removals, photo adds, scoring format/category changes, recap opens/share
  taps and successful shares, applied filters, and successful profile name changes. We send action
  categories and counts, never the title, profile/player/Contact names, scores,
  rating, notes, or photos. Use `recap_share_completed` for successful
  completions (not delivery); it has no share-specific fields. The wizard's
  `session_recap_share_tapped` is a separate measure of intent.
- Automatic PostHog crash/exception reporting after consent; sanitized handled
  errors for failed session saves and profile renames; explicit app launch,
  successful session save, and local journal write failure logs. No OSLog
  forwarding, network tracing, replay, surveys, or ad tracking.
- Handled game suggestion errors use the same consent gate. The only custom
  properties are `provider` (`bgdb`), `endpoint` (`suggest`), `failure_category`
  (`transport`, `http`, `rate_limited`, `unavailable` or `decoding`) and an optional numeric
  `http_status`. A cooldown suppresses repeated rate-limit reports. Empty
  results and cancellations are silent. The SDK receives a fixed error without
  search text, URLs, response bodies, catalog IDs or journal data.

## Wizard dashboard mapping

Keep existing production events so current graphs continue to work. Use
`session_created` for a new save and `session_saved` for an edit; together
they replace the wizard's all-saves `session_saved` series without double
counting. `source` and `score_mode` are unchanged on `session_created`.
Use `play_again_used` in place of `session_play_again_started`. Other
wizard events use the original names. Player suggestions now come from the
new search field, so the source label reflects that UI.

## Consent and verification

App-level event properties are allowlisted. The SDK can associate events using
an anonymous installation identifier after consent; this is not equivalent to
the old independent UUID for every event. Logs remove their SDK identity
context. Events opt out of GeoIP enrichment. Source IP is visible in transit;
keep server-side IP discard enabled. Crash reports contain diagnostic stack
data; redact exception reason strings and do not pass raw application errors.
Person profiles are disabled and the app does not identify a user.

On withdrawal, block the old SDK network generation, cancel its network
tasks, opt out and close the SDK, then remove the version-pinned event/log
queues. The next opt-in checks that cleanup succeeded before starting the SDK.
The SDK's native crash marker is retained so it can recognize a crash recorded
after consent was withdrawn. Reverify all of this before upgrading the SDK;
already delivered data cannot be recalled by turning the switch off.

Run Foundation and native tests using synthetic journals with no production
traffic. Before release, use a separately authorized isolated PostHog test
project to inspect actual event, crash, and log payloads and verify:
- cold launch with no consent sends nothing;
- opt in, lifecycle/screen events and actions produce one intended signal each;
- induced write errors send only the expected diagnostic data;
- opt out with uploads queued/offline, reconnect, relaunch, and opt in again
  without sending the old payloads;
- run an isolated test crash and verify the native share sheet still opens.

Review both GitHub-hosted and self-hosted CI, the combined app/SDK privacy
manifest, dSYM upload needs, and App Store Connect classification for Product
Interaction, identifiers and diagnostics. Publish privacy disclosures only
for the release that actually enables this collection. This PR does not change
the live PostHog dashboard, public Privacy page, or App Store Connect.
