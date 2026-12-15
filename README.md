# Tabletop Ledger

A local-first SwiftUI iPhone app inspired by the original illustrated mockup. No app account required. Minimum target: iOS 17.

## Open and run

1. Open `GameJournal.xcodeproj` in Xcode.
2. Select the **GameJournal** scheme and an installed iPhone simulator, then Run.
3. For a physical iPhone, choose your Apple development team in Signing & Capabilities and use a unique bundle identifier if needed. Use your own Apple development team for device builds.

To install a reviewed PR on an iPhone with TestFlight, see [iPhone PR previews](docs/iphone-previews.md).

## Implemented

- Illustrated forest-and-sun header, warm cream/forest palette, SF Symbols, terracotta action button.
- Session history and personal statistics.
- Type a game title, choose a recent game or search [The Board Game Database](https://theboardgamedb.com/). The editor shows publication years to distinguish editions. Manual entry and recent games work offline.
- Date, reusable internal players, optional scores, multiple winner selection (including no recorded winner), optional single session rating, notes.
- Read-only session detail screens with an Edit action. Unsaved changes are discarded only after confirmation.
- Optional photo-library selection and camera capture. Images are resized to a maximum 1600 pixels and JPEG-encoded, stripping source metadata. Camera permission is requested only when you tap Take photo.
- In the session editor, tap the **…** on a photo, choose **Set as Main Image**, and save to use it in History, All Sessions, and player history. The **Main** badge marks the selection, which defaults to the first photo. Changing the cover keeps the gallery in order and leaves recap sharing unchanged.
- Player profiles and histories, multiple-winner-aware win rates, and head-to-head counts.
- Local atomic JSON persistence, including photo data. New players are added to the internal list only when their session is saved. [Privacy policy](docs/privacy-policy.md)
- Open the gear on Me to edit your display name, manage private iCloud Sync, or share usage analytics. Sync and analytics start off. [iCloud Sync](docs/icloud-sync.md) · [Product analytics](docs/product-analytics.md)

## Statistics

Every selected winner receives one win. Win-rate denominators include only sessions in which the player participated and at least one winner was recorded. No-winner sessions count as games played but not toward win rate. Shared wins are excluded from head-to-head win/loss counts. This first version does not track team assignments, so head-to-head is based on recorded outcomes rather than inferred teams.

## Verification

- Xcode Debug iPhone Simulator builds and model regression tests pass. Simulator resources use local ad-hoc signing.
- Foundation tests passed: ties/multiple winners, losses, no-result exclusion, zero denominator, Codable round-trip, photo-byte round-trip, atomic disk write/read.
- Run `bash scripts/ci/foundation-tests.sh --coverage` for model, store and catalog tests, including a simulated clock and network responses.
- Simulator launch verified on iPhone 18 Pro / iOS 27.2: installed, launched, and visually checked the rendered home screen. The earlier CoreSimulator version mismatch is no longer blocking launch. Session detail/edit navigation, saving, cancellation, and launch animation have been checked in the simulator. Broader device testing remains pending.

### Game suggestions before release

- [ ] Confirm that Ledger’s intended distribution qualifies for keyless noncommercial use under the current [BGDB API terms](https://theboardgamedb.com/api-terms). Check attribution, quotas and [caching requirements](https://docs.theboardgamedb.com/guides/limits-and-caching/) before shipping.
- [ ] In an authorized live check, paste `Dune` and `Parks Europe` once each into the editor. Compare the [suggest response](https://docs.theboardgamedb.com/reference/operations/suggest_games/) with the displayed games and years. Check that expansion-only matches stay out of the list. Stop on a rate limit. Automated tests use synthetic responses.

### Authenticated game suggestions (disabled)

Debug and Release use keyless suggestions. Only the Swift compilation condition `LEDGER_ATTESTED_CATALOG` selects the backend. That route sends a JSON search to `POST https://api.luis.app/api/board-games` with a current Firebase App Check token. Searches require at least two trimmed characters, at most 100 UTF-16 code units and no control characters. The backend owns caching and provider key rotation.

App Attest requires a supported physical device, the production bundle and a non-Debug build. Without proof, local titles and manual saving remain available. The app never retries through another endpoint. A 401 requests fresh proof on the next edit. A 429 pauses searches across editors for `Retry-After`.

Before distribution, complete these checks in a separately authorized rollout.

- [ ] Confirm the [BGDB plan](https://theboardgamedb.com/pricing) permits Ledger’s use. Verify attribution, caching, shared quota, timeouts, a scoped abuse limit and a short token lifetime.
- [ ] Verify the redeployed backend uses its secret manager and checks the exact Firebase project and iOS app. Check that staging rejects missing proof with 401. Resolve any `503 catalog_not_configured` before device testing.
- [ ] Supply the public Firebase registration (`GoogleService-Info.plist`) outside source control and verify App Attest. In an isolated device build, check one Dune search, publication years, linked selection and offline saving. Confirm the provider key never appears in the app or its requests. Stop on rate limit. Expansion reads await [#164](https://github.com/tabletop-ledger/tabletop-ledger/issues/164).
- [ ] Update the privacy disclosure for Ledger’s server and App Check. Keep queries, credentials, identifiers and headers out of logs. Monitor upstream 429s per actual BGDB attempt by operation using `board_game_provider_request`, excluding authentication failures, cache hits and cooldowns. Keep [app diagnostics](docs/product-analytics.md) separate.

## TestFlight

The [production TestFlight workflow guide](docs/testflight.md) covers the daily schedule, signing setup, build provenance, and how to confirm delivery in App Store Connect.

## Intentionally not done yet

- Authenticated catalog rollout, user accounts, team management, monetization.
- Public App Store release and support page.
- End-to-end device validation of camera, Photos picker, keyboard behavior, accessibility/Dynamic Type, and relaunch persistence.
- Session deletion/export and player merging. Existing records can be edited.

This is a compiling first implementation, not an App Store-ready release.

## Tabletop Ledger branding
The display name is Tabletop Ledger; the existing `app.luis.GameJournal` bundle identifier and `game-journal-v1.json` storage remain unchanged. The Xcode scheme is still GameJournal.

`TabletopLaunchScreen.storyboard` supplies the static launch surface. `LaunchExperience` starts with the same 75%-visible brand as the static system screen, finishes the fade over 0.2 seconds, then translates a fixed-height composited landscape and content together over 0.85 seconds. The underlying header stays hidden until handoff. Reduce Motion uses a 0.47-second fade sequence without translation. No network request is required. Returning from background does not replay the animation. Assets are in `GameJournal/Assets.xcassets`.

### Simulator launch-screen signing
Build simulators with local ad-hoc signing enabled (no developer account needed):
```
xcodebuild -project GameJournal.xcodeproj -scheme GameJournal -sdk iphonesimulator -configuration Debug -derivedDataPath /tmp/GameJournalBuild CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- build
```
Do not use `CODE_SIGNING_ALLOWED=NO`: this iOS runtime rejects unsigned storyboard resources with error -67056 and displays a black system launch screen. Ad-hoc signing was verified to resolve it without resetting the simulator or journal data.

## Repository hygiene

The repository contains source, tests, and app artwork only. Local session data, feedback recordings, build products, provisioning profiles, and signing credentials are excluded.
