# Product analytics

| Event | When it fires | Event fields |
| --- | --- | --- |
| `session_created` | After the app successfully writes a new session to the journal. Editing an existing session and failed saves do not emit this event. | `source` is `manual` for **Log game** or `play_again` for a saved replay. `score_mode` is `single` or `breakdown` from the saved session's scoring format. |
| `session_editor_discarded` | Once when the player confirms **Discard changes** for a new session draft. | `source` is `manual` for **Log game** or `play_again` for **Play Again**. |
| `play_again_used` | When **Play Again** opens a new draft. Discarding the draft still counts as opening it. | None. |
| `recap_share_completed` | Once per share when iOS reports a successful recap share. Opening the share sheet, cancelling, and errors do not emit this event. | None. |

Count replay starts from `play_again_used`. Compare aggregate `session_created` and `session_editor_discarded` counts by `source` over the same reporting period. For breakdown usage, divide the `breakdown` count by the sum of the `single` and `breakdown` counts. This measures new saves from opted-in users on app versions that report `score_mode`. Use `recap_share_completed` to count shares that iOS reported as complete. The count gives no evidence of delivery to a recipient. Each event has a new random `distinct_id` required by PostHog's capture API. The payload carries no identifier shared across events.

## Collection controls and defaults

The wrapper uses PostHog's capture API directly, with no SDK dependency. The request body has only the public ingestion token, one of the event names above, and a fixed property schema. `$process_person_profile` is `false` and `$geoip_disable` is `true` on every event. Lifecycle, screen and UI autocapture, session replay, identity linking, feature flags, experiments and error capture are disabled. Share destinations, recipient details, shared images and text, contact and player data, journal IDs, titles, scores, score category names, notes, photos and error messages stay out of the payload.

Analytics is off by default. In the production app on a device, **Me → Share usage analytics** controls whether a new event can send a request. The preference stays local and is checked at capture time; turning it off stops new requests but cannot recall already-sent events. Debug, Simulator, and PR Preview builds do not contact the production project. A Debug Simulator can use a separately configured test token with a synthetic journal. The HTTPS client uses an ephemeral session with cookies, credential storage, caching and redirects disabled. It sends a fixed user agent and language preference. The app keeps no upload queue and schedules no retries. A failed capture cannot block a journal save. Network infrastructure can see the source IP even with GeoIP enrichment disabled.

## Verify with synthetic sessions

The native UI test confirms a discard and saves a draft from each source. It also discards an edit to a saved session, cancels a discard confirmation, and backgrounds and exits the app with a new draft open. On relaunch it checks the ordered event names and sources recorded from serialized PostHog requests. App-hosted tests check consent toggling, both scoring formats, the payload allowlist, and per-event IDs with a fake project token. An app-hosted test invokes the share completion callback with synthetic results and checks the events captured for completion, cancellation, errors, repeated callbacks and opt-out. The store tests verify successful new saves in both scoring formats, including saves with analytics turned off. These checks run offline. [Local verification](../Tests/README.md#symphony-local-verification)

For a supervised check of PostHog receipt, use a dedicated test simulator and a disposable US PostHog project with synthetic data only. Confirm that the project's IP handling, access and deletion settings support this test before uploading. Limit access to the maintainer and delete the project after verification, within seven days of the first upload. Keep ingestion tokens out of source, logs and shared schemes.

Launch a Debug build with a new UUID in `TABLETOP_LEDGER_TEST_JOURNAL_ID`, a base64-encoded synthetic `JournalData` fixture in `TABLETOP_LEDGER_TEST_JOURNAL`, and `TABLETOP_LEDGER_TEST_ANALYTICS=posthog`. Supply that isolated project's ingest token in the local launch environment as `TABLETOP_LEDGER_POSTHOG_TEST_PROJECT_TOKEN`. The following fixture starts with an empty synthetic journal.

```json
{"players":[{"id":"873D50F5-63B4-454E-BCE2-CCBB23665D81","name":"Synthetic Me","isMe":true}],"sessions":[]}
```

Start the app, log a synthetic game, edit that saved game, discard a manual draft, discard one Play Again draft, and save a second. In the test project, verify one creation and one discard per source, plus two Play Again opens. Inspect event properties and confirm that launch and editing produce no events and that the captures create no person profiles or GeoIP properties. Remove the test launch setting and token, then relaunch to turn collection off. Network delivery is best effort.

## Before shipping

Review the disclosure of explicit draft discards and scoring format in **Me → Share usage analytics** and the privacy policy. Update the published policy and confirm that App Store Connect disclosures reflect Product Interaction for Analytics before submitting an analytics-enabled build.

Verify observed delivery with synthetic sessions in a dedicated PostHog test project. Recheck access and retention for the production project and vendor logs. No persistent device identifiers or ad tracking are used by this capture path.

Before releasing recap share counts, review the updated **Me → Share usage analytics** copy and publish the corresponding privacy policy update.

Release rollout, dashboards, feature flags, replay, crash capture and logs are separate decisions.
