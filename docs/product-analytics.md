# Product analytics

| Event | When it fires | Event fields |
| --- | --- | --- |
| `session_created` | After the app successfully writes a new session to the journal. Editing an existing session and failed saves do not emit this event. | `source` is `manual` for **Log game** or `play_again` for a saved replay. |
| `play_again_used` | When **Play Again** opens a new draft. Discarding the draft still counts as opening it. | None. |

Count replay starts from `play_again_used` and group `session_created` totals by `source` to count new logs and saved replays. Each event has a new random `distinct_id` required by PostHog's capture API. The payload carries no identifier shared across events.

## Collection controls and defaults

The wrapper uses PostHog's capture API directly, with no SDK dependency. The request body has only the test project token, one of the event names above, and a fixed property schema. `$process_person_profile` is `false` and `$geoip_disable` is `true` on every event. Lifecycle, screen and UI autocapture, session replay, identity linking, feature flags, experiments and error capture are disabled. Contact and player data, journal IDs, titles, scores, notes, photos and error messages stay out of the payload.

The transport is compiled into Debug simulator builds and enabled only by an explicit launch setting alongside a scratch journal fixture. App Store, physical-device and TestFlight preview builds have analytics disabled. The HTTPS client uses an ephemeral session with cookies, credential storage, caching and redirects disabled. It sends a fixed user agent and language preference. The app keeps no upload queue and schedules no retries. A failed capture cannot block a journal save. Network infrastructure can see the source IP even with GeoIP enrichment disabled.

## Verify with synthetic sessions

The native UI test opens and discards one Play Again draft, opens and saves a second, and logs one new game from History. It records event names and sources from the serialized PostHog requests and checks their order on relaunch. The request test checks the full payload allowlist and per-event IDs with a fake project token. Both checks run offline. [Local verification](../Tests/README.md#symphony-local-verification)

For a supervised check of PostHog receipt, use a dedicated test simulator and a disposable US PostHog project with synthetic data only. Confirm that the project's IP handling, access and deletion settings support this test before uploading. Limit access to the maintainer and delete the project after verification, within seven days of the first upload. Keep ingestion tokens out of source, logs and shared schemes.

Launch a Debug build with a new UUID in `TABLETOP_LEDGER_TEST_JOURNAL_ID`, a base64-encoded synthetic `JournalData` fixture in `TABLETOP_LEDGER_TEST_JOURNAL`, and `TABLETOP_LEDGER_TEST_ANALYTICS=posthog`. Supply that isolated project's ingest token in the local launch environment as `TABLETOP_LEDGER_POSTHOG_TEST_PROJECT_TOKEN`. The following fixture starts with an empty synthetic journal.

```json
{"players":[{"id":"873D50F5-63B4-454E-BCE2-CCBB23665D81","name":"Synthetic Me","isMe":true}],"sessions":[]}
```

Start the app, log a synthetic game, edit that saved game, discard one Play Again draft, and save a second. In the test project, verify one creation per source and two Play Again opens. Inspect event properties and confirm that launch and editing produce no events and that the captures create no person profiles or GeoIP properties. Remove the test launch setting and token, then relaunch to turn collection off. Network delivery is best effort.

## Before shipping

Verify the exact release build and its App Store Connect **App Privacy** answers. This change adds no data collection to the distributed build. Publish the privacy policy at the App Store listing's privacy-policy URL and confirm it matches what that build does. [Privacy policy](privacy-policy.md)

Before any production analytics rollout, review the isolated test results and get approval for production collection. Confirm the consent and opt-out controls, access permissions, retention and deletion for events and vendor logs, and the updated privacy policy. Review **Product Interaction** for the **Analytics** purpose and assess the linkage and tracking answers against the actual payload and provider behavior before enabling collection. If a PostHog SDK is proposed later, audit the pinned version's startup capture, replay, identity, flags and error defaults before use.
