# Production TestFlight delivery

**Production TestFlight** checks `luisaugusto/tabletop-ledger` `main` daily at 17:23 UTC (9:23 a.m. PST or 10:23 a.m. PDT). GitHub can delay scheduled runs. The job checks out the current `main` after it acquires the upload concurrency group, so it evaluates all merges available at that point. Use **Run workflow** on `main` to check sooner or retry. Scheduled runs allow one production upload per UTC date. A manual dispatch can deliver additional changed inputs that day.

The workflow compares a SHA-256 fingerprint with the latest Apple-processed production build. An identical fingerprint skips signing, archiving, and uploading. The job validates the configured internal group and grants it access to the existing build if needed. This lets a change to `ASC_INTERNAL_GROUP_ID` reuse the same build and checkpoint. The fingerprint covers tracked app source, assets, resources, the archive scheme and target build graph, dependency manifests and lockfiles, referenced build configuration, the Xcode and iOS SDK builds, and the signing team. Test-only targets and scheme actions, general documentation, Symphony files, and CI orchestration outside the app build are excluded. Declare new build script inputs with the Xcode build phase's input paths or file lists so changes to them enter the fingerprint.

## Configure once

Create the GitHub environment `testflight-production` with deployments restricted to `main`. The job uses read-only GitHub token permissions and temporary signing files on a GitHub-hosted Mac.

| Environment setting | Value |
| --- | --- |
| Variable `APPLE_TEAM_ID` | Apple Developer team for `app.luis.GameJournal` |
| Variable `ASC_INTERNAL_GROUP_ID` | App Store Connect ID of the app's internal TestFlight group |
| Secrets `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_PRIVATE_KEY` | App Store Connect team API key credentials with access to builds, beta groups, and What to Test, such as an App Manager team key. Store the `.p8` contents as the private-key secret. |
| Secrets `APPLE_DISTRIBUTION_P12_BASE64`, `APPLE_DISTRIBUTION_P12_PASSWORD` | Base64-encoded Apple Distribution certificate and private key in PKCS#12 format, and its import password |
| Secret `APPLE_PROVISIONING_PROFILE_BASE64` | Base64-encoded App Store distribution provisioning profile for `app.luis.GameJournal` |

## Build and retry provenance

The job archives the shared `GameJournal` scheme for iOS using its Release configuration. It preserves the Xcode marketing version and chooses a build number above the project's build number and the production numbers already visible in App Store Connect. The job summary records the bundle, version, build number, exact `main` commit, and fingerprint. Xcode verifies the archive's identity before a standard TestFlight & App Store upload. Delivery ends with assignment to the configured internal testing group. App Review requires a separate owner action.

The app uses Apple system libraries and iOS Data Protection for local journal storage. The archive must contain `ITSAppUsesNonExemptEncryption` as Boolean `false` in the app's `Info.plist`. The upload step checks the archived plist before export. Review the declaration whenever app code or dependencies change how the app uses encryption.

The job saves a small Actions artifact with the reserved build number and source commit before archiving. A retry of the same inputs can reuse that reservation. If Apple already has the build, the workflow resumes processing and group assignment without uploading again. A reservation for different inputs uses that date's scheduled slot. After Apple reports `VALID`, confirms `usesNonExemptEncryption` is `false`, and grants the configured group access, the build's English (U.S.) **What to Test** records the source commit and fingerprint. This checkpoint lives with the Apple build and survives failed workflow runs and expiration of Actions artifacts. Keep those two provenance lines when editing tester notes. The first managed upload establishes the checkpoint if the latest Apple build has no recorded fingerprint.

## Share the upload with Monday release automation

Call the same reusable workflow from the Monday release workflow on `main`. It owns the `testflight-app-luis-gamejournal` concurrency group and the shared build numbering and checkpoint. The caller grants `contents: read` and `actions: read` and consumes `build_id` and `build_number` when the current inputs have a processed build. A scheduled check that reaches the daily limit before uploading a newer fingerprint returns empty outputs. The Monday caller can defer its release when those outputs are empty. The production environment supplies the credentials to the reusable job.

```yaml
jobs:
  testflight:
    permissions:
      actions: read
      contents: read
    uses: ./.github/workflows/testflight.yml
```

## Confirm delivery

After configuring the environment, dispatch **Production TestFlight** from `main` and check the run summary for the version, build number, and App Store Connect build ID. In App Store Connect, open **Tabletop Ledger → TestFlight → iOS Builds** and select that version and build. Check the processing status, export compliance, **What to Test**, and access for the configured internal group. An upload can succeed while Apple is still processing. If the wait times out, check Apple's status and processing email, then rerun to resume. If the workflow reports an unconfirmed declaration, inspect **Export Compliance** for that build, resolve any missing declaration through App Store Connect, and rerun. A rejected build leaves the previous checkpoint available. A second dispatch with identical shipping inputs should report a skip before signing and archiving and confirm that the current internal group has access.

The local fixture suite uses synthetic records and mocked Apple and GitHub responses. Run `python3 -B -m unittest discover -s Tests -p 'test_testflight.py' -v` to check fingerprinting, batching, retries, export compliance, and group access when reusing a build.
