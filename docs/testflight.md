# Production TestFlight delivery

**Production TestFlight** checks `tabletop-ledger/tabletop-ledger` `main` daily at 17:23 UTC (9:23 a.m. PST or 10:23 a.m. PDT). GitHub can delay scheduled runs. The job checks out the current `main` after it acquires the upload concurrency group, so it evaluates all merges available at that point. Use **Run workflow** on `main` to check sooner or retry. Scheduled runs allow one production upload per UTC date. A manual dispatch can deliver additional changed inputs that day.

The workflow compares a SHA-256 fingerprint with the latest Apple-processed production build. An identical fingerprint skips signing, archiving, and uploading. The job validates the configured internal group and grants it access to the existing build if needed. This lets a change to `ASC_INTERNAL_GROUP_ID` reuse the same build and checkpoint. The fingerprint covers tracked app source, assets, resources, the archive scheme and target build graph, dependency manifests and lockfiles, referenced build configuration, the Xcode and iOS SDK builds, and the signing team. Test-only targets and scheme actions, general documentation, and CI orchestration outside the app build are excluded. Declare new build script inputs with the Xcode build phase's input paths or file lists so changes to them enter the fingerprint.

## Configure once

Create the GitHub environment `testflight-production` with deployments restricted to `main`. The daily job uses read-only GitHub token permissions and temporary signing files on a GitHub-hosted Mac. Monday's separate NoMac setup is described below.

Set up the production CloudKit container and its distribution profile before signing a build with iCloud Sync. [Private iCloud Sync checklist](icloud-sync.md#production-and-testflight-checklist)

| Environment setting | Value |
| --- | --- |
| Variable `APPLE_TEAM_ID` | Apple Developer team for `app.luis.GameJournal` |
| Variable `ASC_INTERNAL_GROUP_ID` | App Store Connect ID of the app's internal TestFlight group |
| Secrets `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_PRIVATE_KEY` | App Store Connect team API key credentials with access to builds, App Store versions, beta groups, and What to Test, such as an App Manager team key. Store the `.p8` contents as the private-key secret. |
| Secrets `APPLE_DISTRIBUTION_P12_BASE64`, `APPLE_DISTRIBUTION_P12_PASSWORD` | Base64-encoded Apple Distribution certificate and private key in PKCS#12 format, and its import password |
| Secret `APPLE_PROVISIONING_PROFILE_BASE64` | Base64-encoded App Store distribution provisioning profile for `app.luis.GameJournal` |

## Roll out authenticated catalog search

Both workflows stay on keyless search when `LEDGER_CATALOG_APPROVED_SHA256` is unset. The only early opt-in is **Production TestFlight → Run workflow → attested_catalog_internal_only** on `main`. This checkbox defaults off. The Monday workflow and reusable callers have no smoke-test input.

### Before the first internal build

1. Land the authenticated client from #175 and complete the signed Preview iPhone check in #176. Confirm the shared backend accepts the exact production and Preview App Check identities. Both production paths use `POST https://api.luis.app/api/board-games`. For flagged builds, the planner and archiver require the `LEDGER_ATTESTED_CATALOG` Swift condition and the four `LedgerCatalogFirebase` bindings in the reserved client's `GameJournal/Info.plist`.
2. Enable App Attest for `app.luis.GameJournal` and register that Apple app for App Check in the same Firebase project as Preview. Confirm the production distribution profiles used by both signing paths support App Attest and the existing CloudKit container.
3. Configure these values independently in the protected `testflight-production` environment. Leave approval unset.

| Environment setting | Value |
| --- | --- |
| Variable `LEDGER_FIREBASE_PROJECT_ID` | Shared Firebase project ID |
| Variable `LEDGER_FIREBASE_PROJECT_NUMBER` | Shared numeric project number, matching the plist's `GCM_SENDER_ID` |
| Variable `LEDGER_FIREBASE_PRODUCTION_APP_ID` | Exact production `GOOGLE_APP_ID` from the Firebase console for `app.luis.GameJournal` |
| Variable `LEDGER_FIREBASE_PREVIEW_APP_ID` | Exact `GOOGLE_APP_ID` for `app.luis.GameJournal.preview` in the same project. It must differ from the production ID. Both production builds need this value. |
| Secret `LEDGER_PRODUCTION_FIREBASE_PLIST_BASE64` | Base64 of the unmodified `GoogleService-Info.plist` for `app.luis.GameJournal` |
| Variable `LEDGER_CATALOG_APPROVED_SHA256` | Empty until the iPhone check below passes. Then use the verified build's **Firebase SHA-256** from its job summary. |

Only the planner receives the encoded plist. It checks both Apple app IDs against the project number and matches the production ID, project ID, sender number and bundle to the production plist. For a new archive or retry, it passes the four exact settings and the original plist through a private file on the same runner. Xcode expands those settings in `LedgerCatalogFirebase` on the Release app target. Ship only the production plist. Keep the Preview plist, debug providers and debug tokens out of these jobs. Keep the BGDB provider key on the backend.

Before upload, both workflows check the signed app's bundle and recompute the **Firebase SHA-256** from the four resolved `Info.plist` values and the canonical contents of the bundled `GoogleService-Info.plist`. Missing, unresolved or mismatched values stop delivery. Monday repeats the checks on the exported IPA before sending it. Reservations and receipts store only the catalog mode and digest for this configuration. The shipping fingerprint includes both, so keyless, authenticated Internal Only and authenticated production builds stay distinct even at the same commit.

### Verify and promote

1. After #176, run the first flagged production-bundle build through the manual **TestFlight Internal Only** dispatch. Leave approval unset. Confirm **TestFlight Internal Only**, the production bundle, source SHA, version and build in the summary and App Store Connect. This path sets Xcode's internal-only export restriction and checks Apple's build audience before group assignment or reuse. It cannot prepare an App Store candidate.
2. Install that build on a real iPhone. With synthetic journal data and an uncached title, correlate a fresh search with a successful Vercel `board_game_provider_request` event for search. Select the returned result, save, reopen and check the linked game and year. In airplane mode, enter a title manually, save it and reopen it.
3. Check the authenticated client's controlled failure tests for rejected proof, HTTP 401/403, 429 with Retry-After, an outage and a transport error. Confirm no request goes to the direct keyless endpoint, cooldown applies and local suggestions and manual saving still work. Avoid inducing failures in production. A green build or Simulator test alone cannot establish attestation.
4. After those checks pass, record the exact tested build and commit. Set `LEDGER_CATALOG_APPROVED_SHA256` to the 64-character lowercase **Firebase SHA-256** from that build. The shipping fingerprint is a separate value. This one change enables normal TestFlight and future Monday candidates. Any change to the production plist or the four settings, including the Preview App ID alone, requires a fresh Internal Only check and approval. A previous plist-only digest cannot approve this configuration. Clear the variable to return future builds to keyless search.
5. Check both job summaries on the next authorized runs. The signed app must have the pinned plist, shared endpoint and App Check header, and production App Attest for the production team and bundle. A weekly reservation from another catalog mode or digest stops before reuse or selection, even with a receipt. Restore the exact previous configuration to resume that week or wait for the next unreserved week. Never relabel or replace the pinned build to change modes.
6. Once public production is verified, record the shipped version/build, source SHA, UTC test time, sanitized backend outcome, selectable result, offline save and failure checks in #178. Exclude queries, account or device details, config files, keys, headers and tokens. Do not submit or release as part of testing.

## Build and retry provenance

Daily TestFlight uses `xcode-27` and Monday candidates use `nomac`. Both archive the `GameJournal` scheme in its Release configuration. Both check the archived executable for iOS SDK 27 or later. The app still supports iOS 17. They preserve the Xcode marketing version and reserve a build number above the project's build number and the production numbers already visible in App Store Connect. The job summary records the bundle, version, build number, exact `main` commit and fingerprint. Both verify the archive's identity and signature, and apply signing settings only to the app target so Swift package resource bundles keep their defaults. Daily delivery uses Xcode to upload the build and ends with assignment to the configured internal testing group.

The app uses Apple system libraries and iOS Data Protection for local journal storage. The archive must contain `ITSAppUsesNonExemptEncryption` as Boolean `false` in the app's `Info.plist`. The upload step checks the archived plist before export. Review the declaration whenever app code or dependencies change how the app uses encryption.

The daily job saves a small Actions artifact with the reserved build number and source commit before archiving. A retry of the same inputs can reuse that reservation. If Apple already has the build, the workflow resumes processing and group assignment without uploading again. A reservation for different inputs uses that date's scheduled slot. After Apple reports `VALID`, confirms `usesNonExemptEncryption` is `false`, and grants the configured group access, the build's English (U.S.) **What to Test** records the source commit and fingerprint. This checkpoint lives with the Apple build and survives failed workflow runs and expiration of Actions artifacts. Keep those two provenance lines when editing tester notes. The first managed upload establishes the checkpoint if the latest Apple build has no recorded fingerprint.

## Monday App Store release candidate

**Monday App Store release candidate** starts on `main` at 16:37 UTC on Mondays (8:37 a.m. PST or 9:37 a.m. PDT). **Run workflow** on `main` starts or resumes the current Pacific week's candidate. To resume a previous week, rerun its original Actions run. A rerun uses the Pacific week when the run was first created.

### Production access

- In the existing [NoMac App Store Connect connection](https://nomac.app/docs/ci#sign-and-send-to-testflight), allowlist only `.github/workflows/monday-release.yml` on the default branch `main` of `tabletop-ledger/tabletop-ledger` for `app.luis.GameJournal`. Verify the production team, iCloud capability and distribution profile. Leave preview bundles, reusable workflows and App Review submission disabled for this authorization. This allowlist is an account setting. The workflow cannot establish it.
- Only the direct `candidate` job on `nomac` gets `id-token: write`. It uses the pinned NoMac [sign](https://github.com/nomac-dot-app/actions/blob/d69b8c3c21f6ca8be9719edc2165eccbeee0473e/sign/action.yml) and [TestFlight](https://github.com/nomac-dot-app/actions/blob/d69b8c3c21f6ca8be9719edc2165eccbeee0473e/testflight/action.yml) actions. Keep the certificate, password and provisioning profile secrets for ordinary TestFlight.
- The planner and hosted confirmation step use the existing `ASC_KEY_ID`, `ASC_ISSUER_ID` and `ASC_PRIVATE_KEY` from the `main`-restricted `testflight-production` environment. Keep them scoped to these API steps on Monday. NoMac signing and upload do not provide a general Apple API token. Verify that the team key can read the app, iOS versions, builds, prerelease versions and build relationships, [create an App Store version](https://developer.apple.com/documentation/appstoreconnectapi/post-v1-appstoreversions) and [set the version's build](https://developer.apple.com/documentation/appstoreconnectapi/patch-v1-appstoreversions-_id_-relationships-build). Use the least role supporting those operations, typically App Manager. Team keys can cover other apps on the team. Do not grant Admin access for this task. An authenticated lookup alone does not establish write access.
- For an HTTP 401 or 403, verify the protected environment and the key's access to the failing operation before retrying. Do not enable a submission action or remove keys used by ordinary TestFlight or the separate version check.

### Planning and recovery

The first plan reads the Release `MARKETING_VERSION` from the current `main` checkout. It reuses a unique editable iOS draft without changing its release mode. If the version is absent and no other iOS version is in progress, it creates that exact version with manual release. A create conflict requires a fresh lookup of the exact editable version. Resolve a blocked state in App Store Connect or correct the version on `main` before making a new reservation. A different selected build stops delivery. Review it and clear it manually only if a replacement is intended.

A new Pacific week reserves its own production number, even for identical shipping inputs. Keep the `testflight-intent-<number>` and `testflight-uploaded-<number>` Actions artifacts for recovery. The reservation fixes the source commit, fingerprint, version and build number for the week. A change on `main` applies to the next unreserved candidate. The archive uses the reserved number regardless of NoMac's suggestion. The workflow verifies the archive, exported IPA and NoMac send result against the reservation.

The workflow holds the daily production lock through both jobs. After NoMac acknowledges the send, the workflow saves the matching reservation as an upload receipt. The hosted `confirm` job waits for Apple for up to 25 minutes. If interrupted, rerun the original workflow. An existing receipt or visible reserved build skips signing and upload, even when Apple is still processing. Without either, the workflow retries the reserved source. If a send result fails verification, inspect NoMac and App Store Connect before retrying.

### Verify an authorized run

Dispatch **Monday App Store release candidate** on `main` after confirming production access. Check the job summaries separately.

1. Verify the created or reused iOS draft, Pacific week, source SHA, marketing version and build number.
2. For a new upload, verify the NoMac runner and production signing, then the acknowledged bundle, version and build. A NoMac upload ID identifies the send only. A rerun should report reuse.
3. Confirm Apple reports the exact iOS build as `VALID`, unexpired, eligible for App Store use and export compliant. The job checks the same draft and its current selection, attaches the Apple build ID only when empty and reads the relationship back. A matching selection needs no write.
4. Open **App Store Connect → Tabletop Ledger → Distribution** and compare the iOS draft and selected build with the summary. Verify a second run reuses both. The workflow never submits for App Review or releases the app. Check the existing release mode before any manual submission.

## Daily App Store version bump

**App Store version bump** checks `main` at 16:13 UTC daily. It can also run on demand from `main`. It reads the iOS App Store version for `app.luis.GameJournal` whose version string matches `main`. Approved versions awaiting release, processing for distribution, and released versions can advance the patch. For example, approval of `1.0.1` opens a PR that sets the app's Debug and Release `MARKETING_VERSION` to `1.0.2`.

The workflow serializes runs, checks for an open PR with the same bump, and rechecks `main` before opening a PR. If a run creates the branch and stops before opening the PR, a later run can reuse the branch after verifying its contents. The PR goes through the regular review and test checks.

Create these GitHub environments with deployments restricted to `main`.

| Environment | Configuration |
| --- | --- |
| `app-store-version-check` | Set `ASC_KEY_ID`, `ASC_ISSUER_ID`, and `ASC_PRIVATE_KEY` to a dedicated App Store Connect team API key with the least privilege needed to list apps and read their App Store versions. |
| `app-store-version-pr` | Set the `VERSION_PR_APP_ID` variable and the `VERSION_PR_APP_PRIVATE_KEY` secret for a GitHub App installed on this repository with Contents and Pull requests write access. |

The built-in GitHub token has read-only permissions. Only the PR job mints a short-lived installation token for the repository so the bot's PR can run the normal `pull_request` checks. App Store Connect credentials are available only to the lookup step.

## Confirm delivery

After configuring the environment, dispatch **Production TestFlight** from `main` and check the run summary for the version, build number, and App Store Connect build ID. In App Store Connect, open **Tabletop Ledger → TestFlight → iOS Builds** and select that version and build. Check the processing status, export compliance, **What to Test**, and access for the configured internal group. An upload can succeed while Apple is still processing. If the wait times out, check Apple's status and processing email, then rerun to resume. If the workflow reports an unconfirmed declaration, inspect **Export Compliance** for that build, resolve any missing declaration through App Store Connect, and rerun. A rejected build leaves the previous checkpoint available. A second dispatch with identical shipping inputs should report a skip before signing and archiving and confirm that the current internal group has access.

The local fixture suite uses synthetic records and mocked Apple and GitHub responses. Run `python3 -B -m unittest discover -s Tests -p 'test_*.py' -v` to check the catalog rollout, fingerprinting, daily batching, weekly reservations and retries, NoMac workflow permissions and action interfaces, archive and receipt validation, draft creation, build selection, and internal group access. It cannot verify account permissions, managed signing or live delivery.
