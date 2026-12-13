# Product analytics

| Event | When it fires | Event fields |
| --- | --- | --- |
| `session_created` | After the app successfully writes a new session to the journal. Editing an existing session and failed saves do not emit this event. | `source` is `manual` for **Log game** or `play_again` for a saved replay. `score_mode` is `single` or `breakdown` from the saved session's scoring format. |
| `play_again_used` | When **Play Again** opens a new draft. Discarding the draft still counts as opening it. | None. |

Count replay starts from `play_again_used` and group `session_created` totals by `source` to count new logs and saved replays. For breakdown usage, divide the `breakdown` count by the sum of the `single` and `breakdown` counts. This measures new saves from opted-in users on app versions that report `score_mode`. Each event has a new random `distinct_id` required by PostHog's capture API. The payload carries no identifier shared across events.

## Collection controls and defaults

The wrapper uses PostHog's capture API directly, with no SDK dependency. The request body has only the public ingestion token, one of the event names above, and a fixed property schema. `$process_person_profile` is `false` and `$geoip_disable` is `true` on every event. Lifecycle, screen and UI autocapture, session replay, identity linking, feature flags, experiments and error capture are disabled. Contact and player data, journal IDs, titles, scores, score category names, notes, photos and error messages stay out of the payload.

Analytics is off by default. In the production app on a device, **Me → Share usage analytics** controls whether a new event can send a request. The preference stays local and is checked at capture time; turning it off stops new requests but cannot recall already-sent events. Debug, Simulator, and PR Preview builds do not contact the production project. A Debug Simulator can use a separately configured test token with a synthetic journal. The HTTPS client uses an ephemeral session with cookies, credential storage, caching and redirects disabled. It sends a fixed user agent and language preference. The app keeps no upload queue and schedules no retries. A failed capture cannot block a journal save. Network infrastructure can see the source IP even with GeoIP enrichment disabled.

## Verify with synthetic sessions

The native UI test opens and discards one Play Again draft, opens and saves a second, and logs one new game from History. It records event names and sources from the serialized PostHog requests and checks their order on relaunch. The request test checks both scoring formats, the full payload allowlist and per-event IDs with a fake project token. The store tests verify successful new saves in both scoring formats, including saves with analytics turned off. These checks run offline. [Local verification](../Tests/README.md#symphony-local-verification)

For a supervised check of PostHog receipt, use a dedicated test simulator and a disposable US PostHog project with synthetic data only. Confirm that the project's IP handling, access and deletion settings support this test before uploading. Limit access to the maintainer and delete the project after verification, within seven days of the first upload. Keep ingestion tokens out of source, logs and shared schemes.

Launch a Debug build with a new UUID in `TABLETOP_LEDGER_TEST_JOURNAL_ID`, a base64-encoded synthetic `JournalData` fixture in `TABLETOP_LEDGER_TEST_JOURNAL`, and `TABLETOP_LEDGER_TEST_ANALYTICS=posthog`. Supply that isolated project's ingest token in the local launch environment as `TABLETOP_LEDGER_POSTHOG_TEST_PROJECT_TOKEN`. The following fixture starts with an empty synthetic journal.

```json
{"players":[{"id":"873D50F5-63B4-454E-BCE2-CCBB23665D81","name":"Synthetic Me","isMe":true}],"sessions":[]}
```

Start the app, log a synthetic game, edit that saved game, discard one Play Again draft, and save a second. In the test project, verify one creation per source and two Play Again opens. Inspect event properties and confirm that launch and editing produce no events and that the captures create no person profiles or GeoIP properties. Remove the test launch setting and token, then relaunch to turn collection off. Network delivery is best effort.

## Before shipping

Review the scoring format disclosure in the updated **Me → Share usage analytics** description and privacy policy. Update the published policy and confirm that App Store Connect answers cover scoring format under Product Interaction for Analytics before submitting an analytics-enabled build.

Verify observed delivery with synthetic sessions in a dedicated PostHog test project. Recheck access and retention for the production project and vendor logs. No persistent device identifiers or ad tracking are used by this capture path.

The wizard dashboard’s session/screen funnels and crash/log checks do not apply to this narrower rollout. Create event counts for `play_again_used` and split `session_created` by `source`; per-event IDs intentionally cannot join those into a user-level funnel. Release rollout, dashboards, feature flags, replay, crash capture and logs are separate decisions.

### Disclosure review for the PostHog iOS SDK rollout

- Review the pinned SDK privacy manifest and the archive's combined privacy report. Check the required-reason APIs and collection declarations against the SDK configuration and payloads observed in the isolated test project.
- Review the App Store Connect categories for Product Interaction, Crash Data, Other Diagnostic Data and any device or installation identifiers against those payloads. Confirm the analytics purpose, linkage and tracking answers. Check how SDK-generated identifiers associate events and whether withdrawal and a subsequent opt-in start a fresh identity.
- Update the published privacy policy to describe the optional lifecycle, screen and feature data, crash reports, handled errors, structured logs, and associated app and device information sent to PostHog. Explain the consent and withdrawal controls, account for source IP and vendor retention, and verify that replay and ad tracking are disabled.
- Match the launch and Me disclosures to the verified payloads. Check automatic diagnostic fields for raw error text and journal content before enabling production delivery.
