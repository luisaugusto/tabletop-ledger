# Production TestFlight delivery

**Production TestFlight** checks `luisaugusto/tabletop-ledger` `main` daily at 17:23 UTC (9:23 a.m. PST or 10:23 a.m. PDT). GitHub can delay scheduled runs. The job checks out the current `main` after it acquires the upload concurrency group, so it evaluates all merges available at that point. Use **Run workflow** on `main` to check sooner or retry. Scheduled runs allow one production upload per UTC date. A manual dispatch can deliver additional changed inputs that day.

The workflow compares a SHA-256 fingerprint with the latest Apple-processed production build. An identical fingerprint skips signing, archiving, and uploading. The job validates the configured internal group and grants it access to the existing build if needed. This lets a change to `ASC_INTERNAL_GROUP_ID` reuse the same build and checkpoint. The fingerprint covers tracked app source, assets, resources, the archive scheme and target build graph, dependency manifests and lockfiles, referenced build configuration, the Xcode and iOS SDK builds, and the signing team. Test-only targets and scheme actions, general documentation, Symphony files, and CI orchestration outside the app build are excluded. Declare new build script inputs with the Xcode build phase's input paths or file lists so changes to them enter the fingerprint.

## Configure once

Create the GitHub environment `testflight-production` with deployments restricted to `main`. The job uses read-only GitHub token permissions and temporary signing files on a GitHub-hosted Mac.

Set up the production CloudKit container and its distribution profile before signing a build with iCloud Sync. [Private iCloud Sync checklist](icloud-sync.md#production-and-testflight-checklist)

| Environment setting | Value |
| --- | --- |
| Variable `APPLE_TEAM_ID` | Apple Developer team for `app.luis.GameJournal` |
| Variable `ASC_INTERNAL_GROUP_ID` | App Store Connect ID of the app's internal TestFlight group |
| Secrets `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_PRIVATE_KEY` | App Store Connect team API key credentials with access to builds, App Store versions, beta groups, and What to Test, such as an App Manager team key. Store the `.p8` contents as the private-key secret. |
| Secrets `APPLE_DISTRIBUTION_P12_BASE64`, `APPLE_DISTRIBUTION_P12_PASSWORD` | Base64-encoded Apple Distribution certificate and private key in PKCS#12 format, and its import password |
| Secret `APPLE_PROVISIONING_PROFILE_BASE64` | Base64-encoded App Store distribution provisioning profile for `app.luis.GameJournal` |

## Build and retry provenance

Daily TestFlight and weekly App Store candidates share the `xcode-27` runner and archive the `GameJournal` scheme in its Release configuration. The upload step checks the SDK version in the archived executable and requires iOS SDK 27 or later. The app still supports iOS 17. The job preserves the Xcode marketing version and chooses a build number above the project's build number and the production numbers already visible in App Store Connect. The job summary records the bundle, version, build number, exact `main` commit, and fingerprint. The job verifies the archive's identity and signature before Xcode validates and uploads it using standard TestFlight & App Store distribution. Daily delivery ends with assignment to the configured internal testing group. The archive applies its provisioning profile to the GameJournal app target only; Swift package resource bundles keep their default signing settings.

The app uses Apple system libraries and iOS Data Protection for local journal storage. The archive must contain `ITSAppUsesNonExemptEncryption` as Boolean `false` in the app's `Info.plist`. The upload step checks the archived plist before export. Review the declaration whenever app code or dependencies change how the app uses encryption.

The job saves a small Actions artifact with the reserved build number and source commit before archiving. A retry of the same inputs can reuse that reservation. If Apple already has the build, the workflow resumes processing and group assignment without uploading again. A reservation for different inputs uses that date's scheduled slot. After Apple reports `VALID`, confirms `usesNonExemptEncryption` is `false`, and grants the configured group access, the build's English (U.S.) **What to Test** records the source commit and fingerprint. This checkpoint lives with the Apple build and survives failed workflow runs and expiration of Actions artifacts. Keep those two provenance lines when editing tester notes. The first managed upload establishes the checkpoint if the latest Apple build has no recorded fingerprint.

## Monday App Store release candidate

**Monday App Store release candidate** starts on `main` at 16:37 UTC on Mondays (8:37 a.m. PST or 9:37 a.m. PDT). **Run workflow** on `main` starts or resumes the current Pacific week's candidate. To resume a previous week, rerun its original Actions run. A rerun uses the Pacific week when the run was first created.

The first successful plan of the week reserves the latest trusted `main` commit and a unique build number. A new week gets its own build even when shipping inputs are identical. Daily and weekly runs share the `testflight-production` environment, build numbering, and upload lock. Keep the reservation and upload receipt artifacts for recovery. A retry resumes Apple processing when the reserved build is visible or Xcode already acknowledged the upload. Otherwise it retries the same commit, version, and build number.

In App Store Connect, open an editable iOS App Store version matching `MARKETING_VERSION` before preparing a candidate. If the version is missing or locked, the run stops with an owner handoff. Correct the version on `main` when a new version is needed. A change after the week's reservation applies to the next unreserved candidate. For signing failures, verify the production certificate, profile, and team settings in `testflight-production`, then rerun.

The run summary gives the marketing version, build number, source commit, and App Store Connect link. **Uploaded** means Apple processing or App Store availability still needs confirmation. **Ready to select** means Apple processed the standard build, export compliance is confirmed, and the matching iOS App Store version is editable. Open that version's **Build** picker and verify the reported version and build number. The owner selects the build, manages the listing, submits it for review, and controls release.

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

The local fixture suite uses synthetic records and mocked Apple and GitHub responses. Run `python3 -B -m unittest discover -s Tests -p 'test_testflight.py' -v` to check fingerprinting, daily batching, weekly reservations and retries, archive validation, App Store readiness, and internal group access.
