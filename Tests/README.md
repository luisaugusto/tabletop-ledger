# PR tests and application coverage

### GitHub Actions lanes

- **Same-repository pull requests:** NoMac runs fast Python and host Swift
  checks plus an unsigned Simulator build of the exact PR head. The workflow
  uploads a ZIP and links it on the PR. It does not boot Simulator or run
  XCTest. Claude reviews the actual PR rather than the synthetic merge group.
  Fork PRs are not sent to the paid runner; a maintainer must use a reviewed
  in-repository branch to run these required checks.
- **Merge queue:** NoMac runs the complete suite against
  `merge_group.head_sha` (latest main plus queued changes). The full run
  builds the app and test bundles and enforces the existing **70%** combined
  app coverage gate. A missing, failed, or canceled full run cannot satisfy
  the required checks. The queue does not rebuild a separate downloadable
  preview. Keep **Require merge queue** active on the default branch.
- **Manual Simulator download:** Actions → PR tests → Run workflow on
  `main` also accepts a same-repository PR number and full head SHA. The
  download appears in run artifacts. Signed iPhone preview is unchanged.
- **CodeQL:** Continues on GitHub-hosted runners with its supported Xcode.

NoMac must be connected to the organization repository and have credit.
NoMac uses a fresh runner and the full suite enables stock Simulator services.
The workflows use read-only checkout permissions and don't use signing secrets
for Simulator work.

Maintainers retiring the previous local runner can use the
[one-time handoff checklist](../docs/automation-handoff.md).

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
records. If you share a personal Simulator device set, use a disposable host or
hosted CI for the full suite. You can also [compile the app and test bundles
without launching a simulator](#compilation-without-launching-a-simulator).

GitHub Actions puts iOS results in a fresh runner temporary directory for each
run and retry, and publishes a separate `test-and-coverage-reports-attempt-N`
artifact. A local repeat run still refuses to reuse the default
`build/ci/TestResults.xcresult`; move that bundle aside or set
`IOS_TEST_REPORT_DIR` to a new directory and point the coverage command at it.
Any compiler or test failure exits nonzero. The workflow's coverage step also runs after test
failure to report missing coverage; it cannot turn a failed test job green.

### iPad Simulator

The existing iPhone suite and coverage gate still run on iPhone. The iPad UI cases skip there. On a disposable Mac with the iOS 27.2 runtime, run the following from the repository root to exercise a fresh, full-screen 13-inch iPad Pro. Use another installed 13-inch model and matching runtime if needed.

```sh
(
  set -eu
  ipad=$(xcrun simctl create "Ledger iPad $(uuidgen)" \
    com.apple.CoreSimulator.SimDeviceType.iPad-Pro-13-inch-M5-12GB \
    com.apple.CoreSimulator.SimRuntime.iOS-27-2)
  trap 'xcrun simctl shutdown "$ipad" >/dev/null 2>&1 || true; xcrun simctl delete "$ipad"' EXIT
  xcodebuild -project GameJournal.xcodeproj -scheme GameJournal \
    -configuration Debug -destination "platform=iOS Simulator,id=$ipad" \
    -derivedDataPath build/ipad/DerivedData -disableAutomaticPackageResolution \
    -parallel-testing-enabled NO -enableCodeCoverage YES \
    -only-testing:GameJournalUITests/IPadSessionUITests \
    -only-testing:GameJournalUITests/SessionRecapUITests/testShareSheetCancellationKeepsPhotoSelectionAndSavedJournal \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO test
)
```

The smoke cases select a recent session, rotate to landscape, filter All Sessions, verify the detail follows the results, and clear the filters. They also log a game with sync off, edit the winner, relaunch from disk, and open All Sessions from Me. Screenshots in the result bundle use temporary synthetic journals. The share case checks the native popover and verifies the journal bytes after cancellation.

For additional interactive checks, use a disposable iPad Simulator with synthetic records.

- Drag the bottom corner to narrow the window while viewing a session. Verify the same session stays open, Back reveals History, and selecting a filtered result still works. Widen the window and check that the list and detail return together.
- Resize the editor with an unsaved title. Check that the title survives and that Save remains reachable. Repeat with accessibility text sizes, including Me and the History summary.
- Import only synthetic artwork into the test Simulator with `xcrun simctl addmedia <UDID> GameJournal/Assets.xcassets/AppIcon.appiconset/AppIcon.png`. Choose it through **Choose photos**, confirm the attachment, save, and open the photo. Open **Share recap**, verify photo inclusion is off by default and cancel system sharing.
- Simulator sync tests use a synthetic transport. Follow the [two-device checklist](../docs/icloud-sync.md#two-device-checks) separately for live iCloud.

### Adding a fast Swift source

Add extra Foundation-compatible Swift files to the appropriate list in
`Tests/FoundationSources.json`. The manifest accepts only existing regular
`.swift` files under `GameJournal/` and `Tests/`. Keep each suite’s required
inputs and leave out flags, shell commands, and Simulator-only tests.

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
| A new session defaults to Single score | `ScoringUITests.testNewSessionDefaultsToSingleScore` taps Log game with an empty scratch journal and checks the picker, the blank score for Me, and the absence of the category button. |
| A new single score survives relaunch | `SessionEditorUITests.testRecentTitlesAndManualEntry` saves an entered score and checks it in the summary and in the editor after relaunch. |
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

## New-session default scoring (GH-134)

The default-format check ends in the new-session editor. The manual-entry
test covers the journal and Contacts search labels, keyboard and clear
behavior, the disabled in-game match, and blank scores for added players.
After discarding an edit, the test relaunches once without the seed or
synthetic Contacts. It verifies the recorded creation and discard events,
both players in the saved detail, and the original single score and blank
contact score in the reopened editor.

The breakdown test creates a player without a Contacts fixture and verifies
that the player appears in the saved breakdown before and after relaunch.

For a timing comparison, collect the case and suite durations for both
`ScoringUITests` cases and `SessionEditorUITests.testRecentTitlesAndManualEntry`
on the same Mac, Xcode build, and simulator model and runtime. Use the GH-93
procedure for the full PR suite and Actions queue delay.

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
| Each edit route entered the same score and checked it in the saved detail. | Recent sessions, History → All Sessions, Players history, and Me → All Sessions each use a real winner edit and check the changed result, the History tab, and Back to the History root. The score coverage for the Recent edit moved to the checks below in GH-130. |
| All recap photo states repeated the full accessibility summary. | `Tests/main.swift` checks the complete co-winner and blank-score summary with and without photo inclusion. The share UI test still checks the complete initial label, the photo label and switch as they change, and the two rendered preview states. `ApplicationTests.testRecapExportsThePreviewAsPNG` covers the actual photo rendering and export. |
| The Play Again test reopened a seeded no-photo session after analytics verification. | The Play Again flow now opens the saved replay's preview directly and checks that the photo switch is absent. |
| The share test reentered the session after verifying journal bytes. | The share test still presents and dismisses the native share sheet, checks that selection survives dismissal and resets on reopening, and checks the original detail and notes when the preview closes. It then relaunches for the same byte-for-byte journal comparison and checks that the seed row loads. |

The issue reports **4m 07s** for the reference recap suite. Use the GH-93
protocol above to measure the recap suite, UI bundle, and completed job elapsed
for the baseline and candidate, together with combined application line
coverage. A filtered local XCTest run has its own suite and command elapsed.

### Recent and All Sessions editing (GH-130)

`testEditingFromRecentAndAllSessionsReturnsToHistoryRoot` launches once with four
synthetic sessions on distinct fixed dates. It opens the newest session from
Recent and the oldest from All Sessions after checking that the oldest is absent
from Recent. Both routes open Edit, toggle a winner, tap Save, verify the correct
session detail and updated result, then tap Back once. The History tab, Log game
button, and four-session footer verify the return to the History root.

| Score assertion | Where it runs |
| --- | --- |
| Filling the blank score persists the entered value on the original session. | The existing edit check in `Tests/StoreTests.swift` now starts with a blank score, saves `81`, and reopens the synthetic journal to check the entire updated record. |
| The changed single score appears in the saved detail. | `ScoringUITests.testEditingAndReopeningScoringFormats` enters `71` in the editor, saves, checks it in the detail, and reopens the editor to verify that value. |

Both versions used the same four sessions, the same All Sessions edit, and
one iPhone 16 Pro Simulator running iOS 27.2 (24B8117) on an arm64 Mac with
Xcode 27.2 (27B52). For the baseline, a temporary copy restored the original
Recent score edit and its saved-detail assertion. Each run used
`test-without-building` with coverage enabled and selected only this case.

| Recent edit | XCTest case samples (s) | Median case (s) | Median filtered suite (s) |
| --- | --- | ---: | ---: |
| Enter score | 44.571, 43.073, 42.580 | 43.073 | 43.075 |
| Toggle winner | 41.789, 41.988, 41.606 | 41.789 | 41.791 |

The median case was 1.284 s shorter in this local sample. Only the merged
version ran the full suite. All 45 tests passed in 854.379 s from start to
finish in the Xcode result bundle, including 42.751 s for this case.
Combined app coverage was 92.79%. These local runs had no Actions queue time.

### Share-sheet cancellation (GH-132)

`testShareSheetCancellationKeepsPhotoSelectionAndSavedJournal` seeds a saved
session and a synthetic board photo. It opens the real recap preview, verifies
that the photo starts excluded, opts in, and presents and cancels the native
iOS share sheet. The test checks that the photo stays selected after
cancellation, resets when the preview is reopened, and that the original
session details and notes are visible after closing it. Relaunching verifies
the entire saved journal byte for byte before checking that History loads the
seeded session and the declined analytics prompt stays dismissed.

`ApplicationTests.testRecapExportsThePreviewAsPNG` compares rendered output
with and without the photo and verifies the PNG export. The cancellation test
checks the rendered preview's accessibility label in both photo states.
`ApplicationTests.testRecapShareRecordsOnlySuccessfulCompletionsWithConsent`
checks that the native activity controller's cancellation callback emits no
completion event, using an in-memory recorder.

## Play Again and manual save navigation (GH-136)

`SessionRecapUITests.testPlayAgainAndManualSaveOpenNewDetailsAndReturnToHistory`
seeds one original session and its players. It discards a replay and checks the
original score, then uses Play Again, keeps editing after Cancel, and saves a new
session. The test checks the replay detail's score display, opens its recap to
check that the photo switch is hidden, and uses Back to reach History with two
sessions. It also discards a manual draft, then opens a new draft from History,
backgrounds and resumes it, enters a distinct title, and saves. It checks the
manual detail and uses Back to reach History with three sessions. The relaunch
verifies the event order and the source of each discard and save.

| Behavior | Verification |
| --- | --- |
| Discarding edits returns to the original detail and preserves the saved title and score. Only the new draft contributes a discard event. | `SessionEditorUITests.testRecentTitlesAndManualEntry` changes the title and discards the edit. It checks the original detail before its existing relaunch and then verifies the original title and score and the event sequence for manual creation and new-draft discard. |
| A replay prefills the game and roster, generates fresh identities, and resets scores, winners, rating, notes, and photo. | `Tests/main.swift` exercises the replay defaults directly. The navigation test checks the new detail's blank scores to distinguish it from the original with the same title. |
| Creating a draft leaves the original record intact, and saving a replay creates a separate durable record. | `Tests/StoreTests.swift` compares the journal bytes around a discarded replay and reopens the journal to compare the original and saved records. It also checks that manual and replay saves capture their creation sources. |

### Timing

The issue reports a 97 s case on PR #37. The local runs used
the same arm64 Mac and Xcode 27.2 (27B52), with iPhone 17 simulators on iOS 27.2
(24B8117). Each run selected only the target test and seeded the same original
session and players. The device-matched runs used the dedicated test iPhone.

| Version | Simulator | XCTest case | Filtered suite wall time | First History tap to app termination |
| --- | --- | ---: | ---: | ---: |
| Before | Temporary iPhone 17 | 179.677 s | 179.808 s | 114.81 s |
| After | Dedicated iPhone 17 | 154.720 s | 154.766 s | 109.86 s |
| Before | Dedicated iPhone 17 | 146.179 s | 146.222 s | 115.83 s |
| After | Dedicated iPhone 17 | 103.597 s | 103.605 s | 79.48 s |

Both revised runs on the dedicated iPhone spent less time between the first
History row tap and the termination before the analytics verification relaunch.
Whole-case timings include the initial launch and verification relaunch and give
mixed results for an end-to-end speedup. Full Simulator suite duration, full job
elapsed time, and queue delay are pending in GitHub Actions. An earlier baseline
attempt timed out loading Simulator accessibility before the case started.

## Player and Profile edit-return coverage (GH-135)

`testEditingFromPlayerHistoryAndProfileReturnsToHistoryRoot` uses one launch with
the shared synthetic journal fixture. The session starts with scores and no
winner. The test opens the session through the companion’s history in Players,
marks Me as winner, and saves. It opens the same session through See all sessions
on Me, clears the winner, and saves again. After each save it checks the updated
session detail on the selected History tab, then taps Back and verifies the
History root and its one-session count.

`testEditingFromRecentAndAllSessionsReturnsToHistoryRoot` uses the same winner
edit helper for both History entry points. The GH-130 section above lists the
score entry and persistence checks. `Tests/StoreTests.swift` also verifies the
updated winner on the original record after reopening the journal.

For a local comparison, pass
`-only-testing:GameJournalUITests/SessionRecapUITests/testEditingFromPlayerHistoryAndProfileReturnsToHistoryRoot`
to `xcodebuild test` on the same disposable Mac with the same Xcode build,
Simulator model, and runtime. Record the XCTest case and filtered suite
durations from each result. Use the GH-93 protocol for the full recap
suite, UI bundle, job runtime, and Actions queue delay. The local attempts
stopped during XCTest or app startup, so matched timings are pending.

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
iOS 27.2 (24B8117), using Xcode 27.2 (27B52) and arm64. Both runs selected
only `GameJournalUITests/HistoryOverviewUITests/testOverviewAndNavigation`
with coverage enabled. Both fixtures had the same 12-session distribution.

| Timing | Before (`d8a4a13`) | After |
| --- | ---: | ---: |
| XCTest case | 280.104 s | 231.417 s |
| Selected XCTest suite elapsed | 280.203 s | 231.471 s |
| Local elapsed time, including build and Simulator setup | 760.86 s | 696.22 s |
| Full PR Simulator suite | Pending in Actions | Pending in Actions |
| Actions job queue | Pending in Actions | Pending in Actions |

The case time fell by 48.687 s (17.4%) in this single paired sample under
variable Mac load. From the first Full stats frame lookup to the Games played tap,
the overview assertions took 11.37 s before and 1.50 s after. The issue's
58 s self-hosted result is the historical reference. Use the GH-93 timing
report for full-suite and queue measurements.

## Recent game title coverage and timing (GH-133)

`SessionEditorUITests.testRecentTitlesAndManualEntry` seeds two previously logged
games and saves a third through the editor. It checks that suggestions appear on
focus, that typing a mixed-case substring and selecting a title works from both
Log game and Edit, and that selecting a title dismisses the keyboard. It types an
unmatched title, checks that the suggestions disappear, dismisses the keyboard
with Done, and saves the entered title with a Single score. Both suggestion
selections are discarded. After the edit is discarded, the original detail
must reappear. A relaunch with seeding disabled verifies the three History
rows, the saved title and score, and the count on Me. The local recorder checks
for one new-draft discard followed by one manual save. Neither the seeded
sessions nor the discarded edit should emit an event.

`Tests/main.swift` verifies `GameSession.recentTitles` against empty history,
blank and unmatched queries, case-insensitive substring matching, trimming of
surrounding whitespace, original display spelling, newest-first and equal-date
ordering, duplicate titles, and the suggestion limit. The UI test checks how
the editor treats an empty result while the title field has focus.

After the first discard, the editor sheet can still cover Log game. The test
waits for Log game to be hittable before opening each draft, then waits for
the title field before checking for suggestions and tapping it.

The unsigned repair run used an arm64 Mac, Xcode 27.2 (27B52), and a fresh
iPhone 16 Pro Simulator on iOS 27.2 (24B8117) with coverage enabled. Two
consecutive runs of only this case passed in 65.606 s and 63.990 s. The
selected suite took 129.600 s for both iterations together.

Earlier baseline attempts stopped at keyboard focus or app launch, and the
earlier revised attempts stalled at runner launch. No matched baseline is
available to measure a speedup. Full iOS suite time, job elapsed time and
queue delay remain separate measurements for Actions under the GH-93 protocol.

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
`SyncInteractionTests` opens Settings from Me and exercises iCloud Sync status
and confirmation alerts using an in-memory cloud transport. `ProfileUITests`
checks display-name editing, Back to Me, and analytics consent in Settings.
`ProfileNavigationTests` checks the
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
compiler and LLVM tools. For the fast PR checks, omit the flag.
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

This compiles the app and both test bundles. It does not execute iOS tests,
measure application coverage, or verify launch and rendering.

## Local verification (2026-12-07)

On Xcode **27.2**, the model and store Foundation suites passed, along with
seven Python gate tests and all seven native XCTest tests on a dedicated
iPhone Simulator. A repeat run passed the coverage gate with **1,280 / 1,357
executable application lines covered (94.3257%)**.

| Production Swift file | Covered | Total |
| --- | ---: | ---: |
| GameJournalApp.swift | 680 | 692 |
| LaunchExperience.swift | 185 | 186 |
| Models.swift | 28 | 28 |
| SessionEditor.swift | 216 | 278 |
| Store.swift | 37 | 38 |
| Theme.swift | 134 | 135 |

The gate covered all six production Swift files in that revision. The tests
exercised hosted SwiftUI rendering, including the editor and launch experience,
using synthetic fixtures. The run did not include manual interaction or UI
automation of taps, keyboard, camera, or Photos. Local checks also covered
shell syntax, workflow YAML syntax, triggers and permissions, shared scheme
XML, and Xcode project syntax. These measurements came from local runs only.
