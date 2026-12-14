# iPhone PR previews

**Unsigned iOS Simulator build** runs on macOS for every PR, including forks
subject to GitHub's normal Actions approval rules. Its artifact contains a
simulator `.app` and a manifest with the PR number and full head SHA. This is a
compile check. The artifact cannot be installed on an iPhone.

**iPhone preview** signs and uploads reviewed, same-repository PR heads to
internal TestFlight using the Xcode toolchain on the `macos-26` runner. It uses
the `app.luis.GameJournal.preview` bundle ID and the **Ledger Preview** Home
Screen name. The production app and its journal use a separate app container.
The workflow marks the build for internal TestFlight only, which excludes
external testing and App Store submission.

## One-time maintainer setup

Set up the dedicated preview CloudKit container and distribution profile before signing a build with iCloud Sync. [Private iCloud Sync checklist](icloud-sync.md#production-and-testflight-checklist)

1. On the Apple Developer team, register `app.luis.GameJournal.preview` as an
   explicit App ID and create a dedicated iOS app record for it in App Store
   Connect. Create an **App Store Connect** distribution profile for the preview
   App ID and an Apple Distribution certificate with its private key. Create a
   team App Store Connect API key that can upload and look up builds. Use this
   app record for preview workflow uploads so it has its own build numbering.
2. On that app's TestFlight tab, create an internal group for preview testers.
   Add the testers as eligible App Store Connect users and enable automatic
   distribution for the group. Resolve any export compliance prompt on the
   build. If automatic distribution is disabled, add the processed build to
   the group in App Store Connect.
3. Protect the default branch. Configure the GitHub Actions environment
   `iphone-preview` with **Selected branches and tags** allowing only that
   exact branch and no tags. Require a maintainer reviewer, prevent self-review,
   and disable administrator bypass where available. Set these protections
   before adding Apple material. Keep all of the following variables and
   secrets scoped to that environment. If the repository plan cannot enforce
   protected environment approval, use the supervised ad hoc path below.

| Environment variable | Value |
| --- | --- |
| `PREVIEW_TEAM_ID` | Apple Developer team ID |
| `PREVIEW_APP_ID` | Numeric Apple ID of the dedicated App Store Connect app |

| Environment secret | Value |
| --- | --- |
| `PREVIEW_CERTIFICATE_BASE64` | Base64 of the Apple Distribution `.p12` |
| `PREVIEW_CERTIFICATE_PASSWORD` | Password for the `.p12` |
| `PREVIEW_PROFILE_BASE64` | Base64 of the preview app's `.mobileprovision` |
| `PREVIEW_ASC_KEY_BASE64` | Base64 of the App Store Connect API `.p8` key |
| `PREVIEW_ASC_KEY_ID` | App Store Connect API key ID |
| `PREVIEW_ASC_ISSUER_ID` | App Store Connect API issuer ID |

## Request and install a preview

1. Review the full PR diff at its current head. From the protected default
   branch, run **iPhone preview** in GitHub Actions with the open PR number and
   its full head SHA. Allow any current preview run to finish first. The
   environment reviewer verifies the PR and SHA in the request before approving
   signing. The workflow rejects forks, closed PRs, other base branches, and
   a head that has changed. Review and dispatch again after a new commit.
2. After upload, open the **Internal iPhone preview** comment on the PR. It
   contains the reviewed SHA, version and build number, and a link to the exact
   signed workflow attempt. It links to the TestFlight build when Apple has
   indexed it and also links to the preview app's TestFlight build list.
   Subsequent successful uploads update the same comment. A workflow attempt
   gets a distinct build number. If Apple rejects an older run retried after a
   newer upload, dispatch a fresh run for the current reviewed SHA.
3. On a physical iPhone, sign into TestFlight with the invited Apple Account
   and accept the internal invitation. Once Apple finishes processing the
   build and it is available to the group, open **Ledger Preview** in
   TestFlight and install the version and build listed in the comment. Use
   **Previous Builds** to select that build if TestFlight offers a different
   one. Test with synthetic journal entries.

### First hosted run and device verification

Once the workflow is on the protected default branch and the environment is
configured, use a same-repository PR to verify the simulator artifact SHA,
environment approval, TestFlight upload, and first install. Upload a second
reviewed revision of that PR and confirm the comment URL stays the same and
the SHA and build number change. On a fork PR, confirm the unsigned build
runs and the preview request fails at the revision gate before signing.

The protected preview archive applies its distribution profile to the app only,
not Swift package resource bundles. When the reviewed source requires CloudKit,
the preview App ID and its profile must authorize the dedicated preview
container; never use the production container for a preview.

Record the PR number, full SHA, version and build number, workflow attempt URL,
physical iPhone model and iOS version, and whether installation and launch
succeeded. Confirm that **Ledger Preview** and **Tabletop Ledger** can both
open if production is installed on that device. The first physical-iPhone
install is pending.

### Supervised ad hoc distribution

If the dedicated TestFlight app or protected environment is unavailable, a
maintainer can archive the reviewed SHA with the same preview bundle ID and
display name. Register the test iPhones in Apple Developer, create an ad hoc
profile for that App ID and those devices, and export the signed IPA from
Xcode Organizer using **Release Testing**. Install on a registered iPhone
through Apple Configurator or the team's private device distribution service.
Record the SHA, PR number, unique build number, and install result. Share
installation access only with the testers and keep the IPA and signing material
out of GitHub artifacts and comments.
