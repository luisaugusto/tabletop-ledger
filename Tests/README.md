# PR tests and application coverage

### GitHub Actions lanes

- **Pull requests:** GitHub-hosted Xcode 27.2 runs the Python CI regressions
  and fast host Swift suites. It does not start Simulator, run XCTest, measure
  combined coverage, or rent a NoMac. Claude reviews the actual PR, not a
  synthetic merge group.
- **Merge queue:** The unsigned Simulator build and the complete test suite
  run against `merge_group.head_sha` (latest main plus queued changes). The
  full run still combines native and fast Swift coverage and enforces the
  **70%** gate. A missing, failed, or canceled full test/build cannot satisfy
  its required merge-group check. Keep the default-branch **Require merge
  queue** rule active: the same required check names enforce the quick lane
  on PRs and the full lane on queued changes.
- **Manual Simulator download:** In Actions → PR tests → Run workflow on
  `main`, enter the same-repository PR number and its full head SHA. The
  unsigned download is in that run's artifacts. There is no automatic PR
  build comment for this manual route. The separate iPhone preview workflow is
  unchanged.

The queue defaults to GitHub-hosted Xcode 27.2. Set the repository Actions
variable `LEDGER_QUEUE_RUNNER=nomac` only after connecting the NoMac runner to
the new organization and confirming you're willing to pay for queued builds.
On NoMac, tests enable stock Simulator services. Both lanes use read-only
checkout credentials; unsigned Simulator builds need no signing secrets or
developer-account provisioning.

## Run the same checks locally

Use a Mac with Xcode 26 or newer selected and an installed iOS Simulator
runtime. The complete iOS run requires a disposable macOS host or account with
a fresh default CoreSimulator device set, as provided by a GitHub-hosted runner.
Run from the repository root:

```sh
python3 -B -m unittest discover -s Tests -p 'test_*.py' -v
bash scripts/ci/foundation-tests.sh --coverage
bash scripts/ci/ios-tests.sh --disposable-host
python3 scripts/ci/coverage_gate.py build/ci/coverage.json \
  --native-lcov build/ci/foundation/model-tests.lcov \
  --native-lcov build/ci/foundation/store-tests.lcov \
  --xcresult build/ci/TestResults.xcresult --summary build/ci/coverage.md
```

The iOS script requires `--disposable-host` to make this environment requirement
explicit. It creates a **new disposable iPhone 16 Pro simulator** on a compatible
available runtime, runs the shared GameJournal scheme, and deletes only that
simulator on exit. It never selects a pre-existing device. Simulator storage is managed by
CoreSimulator; compiler products, reports, and result bundles go in `build/ci/`
inside this checkout. The test launches use temporary journals with synthetic
records. On a managed worker sharing a personal simulator set, use the trusted
Symphony helper below, a supervised disposable test environment, or hosted CI.

### Adding a fast Swift source

Add extra Foundation-compatible Swift files to the appropriate list in
`Tests/FoundationSources.json`. The manifest is data only: it accepts existing
regular `.swift` files under `GameJournal/` and `Tests/`, not flags, shell
commands, or Simulator-only tests. Keep each suite’s required inputs. Symphony
can reconcile manifest conflicts without changing the protected test script.

### Symphony local verification

For a normal Symphony ticket, run the relevant Python and Foundation checks above.
Compile the app and XCTest bundles for a generic Simulator destination.

```sh
xcodebuild -project GameJournal.xcodeproj -scheme GameJournal \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath build/symphony \
  CODE_SIGNING_ALLOWED=NO build-for-testing
```

Fast checks run on PRs; the merge queue runs the iOS suite and enforces 70% combined app line coverage. Do not
report a compile as a passing XCTest run. A targeted native run is optional for
debugging or screenshots; use the trusted Symphony helper in the full-access
workflow with `--only-testing <target>/<class>/<method>`. It uses its dedicated
iPhone or an owned temporary iPhone if that phone is busy.

GitHub Actions puts iOS results in a fresh runner temporary directory for each
run and retry, and publishes a separate `test-and-coverage-reports-attempt-N`
artifact. A local repeat run still refuses to reuse the default
`build/ci/TestResults.xcresult`; move that bundle aside or set
`IOS_TEST_REPORT_DIR` to a new directory and point the coverage command at it.
Any compiler or test failure exits nonzero. The workflow's coverage step also runs after test
failure to report missing coverage; it cannot turn a failed test job green.

## Self-hosted iOS CI baseline (GH-93)

The **iOS CI timing** section of the Actions summary measures runner steps from
the first timing step through the start of the summary. It includes Foundation
Swift and LCOV, Simulator device creation, the Xcode build and test command,
XCTest bundle and suite durations, the five slowest timed UI cases, coverage,
and the upload window. A duration marked `(cases)` is the sum of recorded case
durations for that group. Failed jobs can retain partial timings and failed case
names. A cancellation can end the job before the summary is written.

For the baseline, an authorized maintainer can use the initial owner PR run and
re-run all jobs after each attempt finishes until there are three comparable
successes. Use the same tested SHA, self-hosted runner ID, Xcode version and build,
iOS runtime, and workflow settings for each attempt. The summary records the
tested workflow SHA, Xcode version and runtime. Record the runner ID from Actions
and the combined application line coverage from the coverage summary.

Use the completed **Tests and 70% app coverage** job record for each specific
attempt. Queue delay is job `started_at` minus job `created_at`. Full job
elapsed is job `completed_at` minus job `started_at`. The completed record also
has the upload step's start and finish timestamps. If a timestamp is absent,
record that duration as unavailable. The runner's upload window also includes
the transitions between steps.

To format job timestamps, supply the Actions job object for that job ID to the
offline timing script. For a maintainer with repository read access, the command
below retrieves the object and prints the three durations.

```sh
gh api 'repos/OWNER/REPO/actions/jobs/JOB_ID' | python3 -B scripts/ci/ios_ci_timing.py --job-json
```

Record each successful job link and attempt below, then take the middle of the
three **full job elapsed** values. Keep a separate log of failed, cancelled, and
incomparable attempts, with their links, outcomes, and any retries they prompted.

| Successful job link | Attempt | Queue delay | Full job elapsed | Swift executables | App-hosted cases | UI cases | Combined coverage |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Pending | | | | | | | |
| Pending | | | | | | | |
| Pending | | | | | | | |

**Tested SHA, runner ID, toolchain, runtime, and median** pending hosted runs.

## Scoring coverage and timing (GH-94)

`ScoringUITests.testEditingAndReopeningScoringFormats` starts with an isolated,
synthetic session that already has single scores, players, and an inactive
breakdown. It uses the editor to add a category, enter a subtotal, save, and
verify the same session after relaunch. It also saves a switch back to single
scores and reopens the editor to verify both sets of scores.

| Assertion | Where it runs |
| --- | --- |
| A new session defaults to Single score and keeps its entered score after relaunch | `SessionEditorUITests.testRecentTitlesAndManualEntry` checks the picker, the score in the reopened editor, and the saved summary after its existing relaunch. |
| Journals without score format, category, or subtotal keys open as Single score, including existing scores, blanks, and the winner | `testScoringPersistence` in `Tests/StoreTests.swift` writes the legacy JSON to a temporary journal and checks the decoded session. |
| Blank subtotals, explicit zero, signed sums, and invalid values | `Tests/main.swift` checks parsing and calculated totals. `testScoringPersistence` checks the exact positive, zero, negative, and missing subtotal data across saves in both formats. |
| Editing and switching formats, totals for each player, and manual winners including co-winners | `ScoringUITests` checks the editor and saved summaries. `testScoringPersistence` reopens both formats from disk and checks the active format, scores, and winners. |
| Invalid input blocks saving and switching, reveals the correct card, and clears when repaired | `ScoringUITests` drives the segmented control, Save, and the subtotal field. |
| Category name trimming, empty-name validation, renaming, removal and cancellation | `ScoringUITests` exercises the category sheet and disclosure controls. `Tests/main.swift` and `testScoringPersistence` check the retained and removed subtotals and recomputed totals. |
| Removing or re-adding a player affects both formats | `ScoringUITests` checks cancellation, removal, and the blank controls for the re-added player. `testScoringPersistence` reopens the journal to verify the removal and the retained roster and scores. |

Compare successful full checks using the GH-93 runner, Xcode, and runtime
criteria above. Collect suite durations from the **iOS CI timing** summary and
job elapsed from the completed **Tests and 70% app coverage** job. Include
`SessionEditorUITests` and UI total so the comparison accounts for the new
location of the single-score check. The issue supplies two reference timings.
Comparable job records and the GH-94 full check result are pending.

| Metric | Issue reference | Comparable before | Comparable after |
| --- | ---: | ---: | ---: |
| `ScoringUITests` | 3m 33s | Pending | Pending |
| Breakdown round trip (legacy before, seeded after) | 2m 39s | Pending | Pending |
| `SessionEditorUITests` | | Pending | Pending |
| UI total | | Pending | Pending |
| Full job elapsed | | Pending | Pending |
| Combined app line coverage | | Pending | Pending |

## Scoring edit and reopen (GH-131)

`ScoringUITests.testEditingAndReopeningScoringFormats` starts with a fixed-date
single-score session in a fresh synthetic journal. It switches to Score
breakdown and adds a category, renames a category, and cancels category removal
in one sheet visit. It exercises invalid input and manual winners and verifies
totals and raw subtotals after saving and relaunching. It also saves a switch
back to Single score and checks that the editor still has the breakdown values.
Player removal and cancellation still use the real editor controls.

The test confirms both category deletions in one sheet visit. It checks that
the first category disappears before removing the last and verifies that the
editor then removes the disclosure controls. `Tests/main.swift` and
`testScoringPersistence` in `Tests/StoreTests.swift` check the intermediate total
of `36` after removing the penalty category. The store check also covers legacy
decoding and both sets of scores across saves and reopens.

The issue reports a **2m 29s** case duration for PR #37. Local baseline and
revised builds used Xcode 27.2 (27B52) and arm64. The dedicated and temporary
simulator launches stalled before XCTest could run the case, so a comparable
before/after case duration is pending. The full Simulator suite duration, PR
job elapsed time, and Actions queue delay are also pending as separate
measurements.

## Recap and session navigation (GH-95)

`SessionRecapUITests` uses four seeded journals and six app launches, including
two verification relaunches. It previously used seven journals and nine
launches.

| Previous checks | Current coverage |
| --- | --- |
| Manual entry appeared in both the log-game and Play Again tests. | `testPlayAgainAndManualSaveOpenNewDetailsAndReturnToHistory` taps through manual creation once. It checks the new detail and Back to History for both save flows, discards a replay and checks the original score, and verifies both creation sources and Play Again events on relaunch. |
| Each edit route entered the same score and checked it in the saved detail. | `testEditingFromRecentAndAllSessionsReturnsToHistoryRoot` still enters a score in Recent sessions and verifies it in the detail. History All Sessions, Players history, and Me → All Sessions use a real winner edit and check the changed result, the History tab, and Back to the History root. `StoreTests.swift` reopens the journal immediately after an edit and checks the updated score and the rest of the original record. |
| All recap photo states repeated the full accessibility summary. | `Tests/main.swift` checks the complete co-winner and blank-score summary with and without photo inclusion. The share UI test still checks the complete initial label, the photo label and switch as they change, and the two rendered preview states. `ApplicationTests.testRecapExportsThePreviewAsPNG` covers the actual photo rendering and export. |
| The Play Again test reopened a seeded no-photo session after analytics verification. | The Play Again flow now opens the saved replay's preview directly and checks that the photo switch is absent. |
| The share test reentered the session after verifying journal bytes. | The share test still presents and dismisses the native share sheet, checks that selection survives dismissal and resets on reopening, and checks the original detail and notes when the preview closes. It then relaunches for the same byte-for-byte journal comparison and checks that the seed row loads. |

The issue reports **4m 07s** for the reference recap suite. Use the GH-93
protocol above to measure the recap suite, UI bundle, and completed job elapsed
for the baseline and candidate, together with combined application line
coverage. A filtered local XCTest run has its own suite and command elapsed.

## History overview navigation (GH-129)

`HistoryOverviewUITests.testOverviewAndNavigation` seeds 12 synthetic sessions
oldest first, with eight inside the 30-day window and four older. A fixed
reference date keeps the app's History window aligned with the fixture.

| Behavior | Verification |
| --- | --- |
| Overview metric values, layout, and touch targets | The same UI case checks rendered values, frames, and the noninteractive Win rate tile. |
| Games played and Played with open scoped destinations | The case taps both tiles, checks titles, counts and the older-record exclusions, opens each nested session detail, and returns to History. It also checks that the Players tab shows the older companion. |
| Recent sessions, All Sessions, and Log game | The case checks the newest three rows and their player-count labels, opens a recent detail, scrolls to the oldest record in All Sessions, and opens the editor with the current player preselected. |
| Full stats opens the all-time profile | `testFullStatsReturnsToProfileRoot` taps Full stats from History and verifies the Me tab and all-time profile after previously leaving Me in a nested destination. The overview case still checks the button's touch target. |
| Exact date cutoffs and model calculations | `Tests/main.swift` checks `HistorySummary` at the first included day, one second before it, the final included second, and the next day across daylight saving. The same fixture checks scoped game grouping, counts and win rates. The `sessionsNewestFirst` assertions cover date ordering and same-date ties. |

Both runs passed on the same Mac and dedicated iPhone 17 Simulator with
iOS 27.2 (24B8117), using Xcode 27.2 (27B52) and arm64. The helper selected
only `GameJournalUITests/HistoryOverviewUITests/testOverviewAndNavigation`
with coverage enabled. Both fixtures had the same 12-session distribution.

| Timing | Before (`d8a4a13`) | After |
| --- | ---: | ---: |
| XCTest case | 280.104 s | 231.417 s |
| Selected XCTest suite elapsed | 280.203 s | 231.471 s |
| Helper elapsed, including build and Simulator setup | 760.86 s | 696.22 s |
| Full PR Simulator suite | Pending in Actions | Pending in Actions |
| Actions job queue | Pending in Actions | Pending in Actions |

The case time fell by 48.687 s (17.4%) in this single paired sample under
variable Mac load. From the first Full stats frame lookup to the Games played tap,
the overview assertions took 11.37 s before and 1.50 s after. The issue's
58 s self-hosted result is the historical reference. Use the GH-93 timing
report for full-suite and queue measurements.

## What is measured

The shared scheme instruments the **GameJournal application target**. The iOS
XCTest suite exercises platform integration and renders the actual
SwiftUI history, player list, session details, editor, profiles, launch, and
artwork with synthetic fixtures. Image comparisons check that changing records
changes the rendered screens. Tests also cover the iCloud Sync page at the
largest Dynamic Type size, CloudKit asset encoding and storage reconciliation,
and the PNG exported from the recap preview.

The UI suites use synthetic journals in Debug simulator builds.
`GamesPlayedUITests` opens Games Played, per-title history, and session details
from Me. It edits a title, checks both empty states and the largest Dynamic Type
size, and attaches screenshots to the result bundle.
`SyncInteractionTests` exercises the Me sync settings and confirmation alerts
using an in-memory cloud transport. `ProfileNavigationTests` checks the
accessibility label and count on Profile’s Played with stat and taps it to open
the Players tab with either the player list or its empty state.
`SessionEditorUITests` checks title entry, suggestions in both editor entry
points, keyboard dismissal, and persistence across launches.
`SessionRecapUITests` opens a saved session from History and verifies the recap
preview, native share sheet, and saved journal bytes after dismissal.

`Tests/main.swift` and `Tests/StoreTests.swift` run as separate Foundation
regression executables. They check model and persistence behavior, including
replay, recap text, profile counts, and invalid or unwritable journals.
Use `--coverage` to collect per-source-line LCOV reports via Apple’s Swift
compiler and LLVM tools. For a fast Symphony check, omit the flag.
The [two-device checklist](../docs/icloud-sync.md#two-device-checks)
covers live CloudKit and provisioning verification.

`xccov view --report --json` exports the result bundle. The gate inventories
**every `GameJournal/**/*.swift` file**, including newly added files. Every one
must have a unique valid coverage entry with positive executable line counts.
An unbuilt or missing production file, empty report, malformed counts, duplicate
entry, or inconsistent fraction fails the job. The threshold applies to the
aggregate across all production Swift files.

The gate combines the Xcode archive’s physical source-line counts with both
fast Swift reports by source path and line number, from the same checkout.
A line is covered if either runtime executes it and is counted only once.
The denominator is the union of executable application lines, including
all iOS-only code. Missing or invalid required reports fail the job. `Tests/`, generated
build/toolchain sources, and third-party files outside the application source
tree do not count. There are currently no third-party application sources. Do not
move application code out of the source tree or add exclusions to meet the gate.

The gate prints per-file and aggregate **covered lines / executable lines** and
the aggregate percentage. It sums line counts, rather than averaging file
percentages. It passes exactly when `covered * 10 >= total * 7`, so even 69.999%
fails. The Markdown table appears in the Actions job summary; the JSON, Markdown,
the two LCOV reports, and `.xcresult` are retained as workflow artifacts for 14 days.

To re-check an existing result bundle:

```sh
xcrun xccov view --report --json build/ci/TestResults.xcresult > build/ci/coverage.json
python3 scripts/ci/coverage_gate.py build/ci/coverage.json \
  --native-lcov build/ci/foundation/model-tests.lcov \
  --native-lcov build/ci/foundation/store-tests.lcov \
  --xcresult build/ci/TestResults.xcresult --summary build/ci/coverage.md
```

The Python gate suite invokes the real CLI with synthetic xccov reports and
asserts both exit codes: **70/100 passes**, **69999/100000 fails**, and **69/100
fails even when test/generated files have high coverage**. It also checks weighted
aggregation and missing/invalid coverage. Those fixture checks verify the gate;
they are not evidence of a passing application coverage run.

A maintainer can require **Tests and 70% app coverage** in the repository branch
protection/ruleset after the first hosted run. This ticket does not change
repository settings or grant permissions.

## Compilation without launching a simulator

```sh
xcodebuild -project GameJournal.xcodeproj -scheme GameJournal \
  -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' \
  -configuration Debug -derivedDataPath build/verification/DerivedData \
  -clonedSourcePackagesDirPath build/verification/SourcePackages \
  -disableAutomaticPackageResolution -enableCodeCoverage YES \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build-for-testing
```

This compiles the app and test bundle. It does not execute iOS tests, measure
application coverage, or verify launch/rendering.

## Local verification (2026-12-07)

Local Xcode: **27.2**. Model and store Foundation suites passed. Seven Python
gate tests passed, including passing and below-threshold CLI cases. The trusted
Symphony helper compiled the app and test bundle and ran **all seven native
XCTest tests with zero failures** on its dedicated test iPhone in the default
simulator set. The earlier isolated-set destination-discovery blocker is resolved
by this host helper. No manual device management or macro sandbox workaround was
needed.

Revalidated after the handoff retry without changing the implementation. The
fresh helper run produced `.symphony-local-ios-l7ztw_i8/coverage.json` and
`TestResults.xcresult` in the same directory. Running the existing gate on that
actual app report passed with **1,280 / 1,357 executable application lines covered
(94.3257%)**:

| Production Swift file | Covered | Total |
| --- | ---: | ---: |
| GameJournalApp.swift | 680 | 692 |
| LaunchExperience.swift | 185 | 186 |
| Models.swift | 28 | 28 |
| SessionEditor.swift | 216 | 278 |
| Store.swift | 37 | 38 |
| Theme.swift | 134 | 135 |

All six production Swift files remain in scope. The tests exercised hosted
SwiftUI rendering, including the editor and launch experience, using synthetic
fixtures. No manual interaction or UI automation of taps, keyboard, camera, or
Photos was performed. Shell syntax, workflow YAML syntax and trigger/permission
settings, shared scheme XML, and Xcode project syntax were also checked locally.

**No GitHub Actions run was triggered.** The first hosted PR run must still
confirm execution on the pinned `xcode-27` / Xcode 27.2 environment. Requiring the
check through branch protection remains a maintainer action.
