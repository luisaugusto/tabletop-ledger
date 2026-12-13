# Journal write diagnostics

On production devices, **Me → Share diagnostics** starts off and has its own switch. The app reports a handled exception when an atomic local journal write fails while saving a session or renaming the profile. The editor preserves the draft and shows the save error even if PostHog is unreachable.

The app sends PostHog's `$exception` event over its existing HTTPS Capture API transport. The complete exception consists of a static `JournalWriteError` type and message, `mechanism.handled` set to `true`, and a fixed severity of `error`. The properties identify the failure as `journal_write_failed`, the operation as `save_session` or `rename_profile`, and the app's version and build. Each report uses a new UUID as `distinct_id`, with `$process_person_profile` set to `false` and `$geoip_disable` set to `true`. These are all the app-supplied fields. [PostHog Capture API](https://posthog.com/docs/api/capture), [PostHog iOS installation guide](https://posthog.com/docs/error-tracking/installation/ios)

The app constructs the whole body and uses an ephemeral URL session. The session starts on the first eligible failure, with redirects, cookies, credential storage, caching, and waiting for network connectivity disabled. Turning the switch off cancels outstanding tasks and discards the session. PostHog can retain a request it has already received. The app keeps no upload queue. The project must discard connection IP addresses in addition to disabling GeoIP enrichment on each report.

## Verify offline

Run `bash scripts/ci/foundation-tests.sh`. The store suite forces a real write failure with a missing parent directory and checks rollback, failure routing, consent, and the complete JSON body and explicit HTTP headers. An app-hosted test uses a local `URLProtocol` stub to verify lazy session creation and cancellation on opt-out. [Local iOS verification](../Tests/README.md#symphony-local-verification)

## Verify receipt in a disposable PostHog project

1. Use a dedicated test simulator and a disposable US PostHog project with IP discard enabled and access limited to the maintainer. Use only a synthetic journal. Set these environment variables in a local Debug launch configuration.

   | Variable | Value |
   | --- | --- |
   | `TABLETOP_LEDGER_TEST_JOURNAL` | `failed-write` |
   | `TABLETOP_LEDGER_TEST_DIAGNOSTICS` | `posthog` |
   | `TABLETOP_LEDGER_POSTHOG_TEST_PROJECT_TOKEN` | Ingestion token for the disposable project |

   The fixture selects an empty scratch journal with a missing parent directory so the normal save reaches disk and fails. The fixture accepts the explicit test opt-in only on Debug Simulator builds and rejects the production token. Keep the test token out of shared schemes and logs.

2. Open **Log game**, enter a synthetic title, and tap **Save session** once. Check that the save error appears and the draft remains open. In the test project's **Error Tracking** view, find the handled `JournalWriteError` and confirm the occurrence has `failure_code=journal_write_failed`, `operation=save_session`, and the expected app version and build.
3. Inspect the stored event for the fixed exception fields above, a fresh event-specific `distinct_id`, and the two privacy flags. Check for journal content, stack frames, device or session identifiers, IP addresses, GeoIP enrichment, and unexpected context. Confirm the event created no person profile. Relaunch with the diagnostics mode removed and repeat the failed save to check that the same alert appears without another event. Canceling a draft should also leave the event count unchanged.
4. Remove the test launch settings and token. Record the result without the token or source IP and delete the disposable project within seven days of the first upload.

## Before production rollout

Confirm the live synthetic result and check the production project's IP-discard, access, and retention settings. Verify on an authorized device that both switches start off and that an existing usage analytics opt-in leaves diagnostics off. Review and publish the privacy policy update, and confirm App Store Connect discloses **Other Diagnostic Data** used for **App Functionality** without linking or tracking. The app privacy manifest declares that purpose. Review automatic crash capture separately if Apple Organizer leaves a gap. [Privacy policy](privacy-policy.md)
