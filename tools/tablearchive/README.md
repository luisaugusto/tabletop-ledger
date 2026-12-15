# TableArchive game names · #124

This private comparison runs outside the Ledger project. The app's recent titles, manual entry and default behavior are unchanged. The demo uses synthetic results and the same lookup model as the comparison. Only the separate `compare-live` command sends requests. It uses fixed public game names and test strings, never the contents of the text field or journal. No key, cover art, alternate provider or paid plan is involved.

## Findings from the Simulator

- The demo offers a choice between selecting a suggestion and keeping the typed text. In the simulated 429 state the title and manual action stayed available. Switching the simulated response starts a fresh scenario.
- The offline checks exercised all nine requests in order. They retained five names in server order, reported a match in sixth place, preserved duplicate names with different years and flagged missing or conflicting expansion information. These ranks describe test fixtures only.
- A 429 stopped the comparison and marked remaining cases skipped. In the interactive model, both delay seconds and an HTTP date blocked further requests across titles. A missing or invalid `Retry-After` uses 60 seconds. A repeated edit during that interval produced no extra request or diagnostic.
- Offline, timeout, HTTP 503 and malformed responses preserved the input. Empty arrays, 204, cancellations and late superseded results produced no error event. Repeating a fresh cacheable query avoided another request.
- **Live results are pending for all nine cases.** This worker could contact only build dependencies. There are no measured TableArchive names, ranks, misses or response times yet. The response schema, expansion markers, licensing and cache terms also need provider verification. The screenshots show mock data. No provider decision follows from these tests.

## Reproduce offline

From the repository root with Xcode and a booted iPhone Simulator (iOS 17 or later), run the following commands. Replace `booted` with its UDID if multiple devices are running.

```sh
bash tools/tablearchive/run.sh test booted
bash tools/tablearchive/run.sh demo booted
bash tools/tablearchive/run.sh demo booted 429
bash tools/tablearchive/run.sh build-comparison
```

The default command is `test`. The demo installs a separate `dev.ledger.TableArchiveLab` bundle. Type `Ever`, select a suggestion or use the typed name. Try **Empty**, **Offline** and **429** with the same input. Neither the test nor the demo compiles the network transport. Build products stay in `build/tablearchive/`.

## Comparable sample

Use the same settings, device, network and queries for #125. The issues specify the categories and named examples. The exact recent, obscure, prefix and no-match inputs in PR #127 were unavailable in the supplied checkout and discussion. Align those four values in `Sample.cases` in [Comparison.swift](Comparison.swift) before comparing results.

| Case | Query | Expected title or behavior |
| --- | --- | --- |
| Base | Wingspan | Wingspan |
| Base | Everdell | Everdell |
| Expansion | Everdell: Newleaf | Everdell: Newleaf |
| Standalone | Ticket to Ride: Europe | Ticket to Ride: Europe |
| Recent | The Old King's Crown | The Old King's Crown |
| Obscure | The Mushroom Eaters | The Mushroom Eaters |
| Prefix | wings | Wingspan |
| Typo | wingspn | Wingspan |
| Negative control | zzqvledgernomatch7391 | No suggestions |

For a separately authorized evaluation, run once from the repository root after the offline build. This command contacts TableArchive and writes a local JSON report.

```sh
bash tools/tablearchive/run.sh compare-live booted > build/tablearchive/results.json
```

The runner makes at most nine sequential, keyless `GET https://tablearchive.dev/v1/items/suggest?q=…` requests. It uses a single ephemeral session with a 10-second timeout, no cookies, no redirects and no retries. It waits 1.5 seconds between samples plus a 300 ms debounce. Elapsed milliseconds span the request through receipt of the response body, excluding those waits and decoding. Each query yields a single observation.

Each row includes the sample, outcome, first five suggestions and review notes. Status, milliseconds and one-based rank appear when available. Ranking uses a case-insensitive exact title after trimming, with explicit matching type preferred. A type conflict alone counts as a miss. A title-only match needs review. Check duplicate names, years and editions before accepting a rank. Failures and skipped cases are separate from misses.

### Expansion and quota checks

Compare the [suggest endpoint](https://tablearchive.dev/docs/api/get-items-suggest) with the Everdell, Newleaf and Europe results. The decoder accepts names or rows in a list or under `suggestions`, `data`, `items` or `results`. Its provisional interpretation uses `isExpansion` / `is_expansion` or a recognized type label. A colon never determines type. If the service omits a marker, record that ambiguity. Verify the real field meanings before treating any classification as authoritative.

Issue #124 records the [anonymous limit](https://tablearchive.dev/docs/rate-limits) as **50 requests per minute per IP**. Other clients can share that budget. On 429 the runner stops and records the remaining wait in `retryAfterSeconds`. Respect that delay before another run. Cache entries are in memory only, require explicit `max-age`, account for `Age`, expire within 60 seconds and honor `no-store` and `no-cache`. Before any public rollout confirm current quota, caching, attribution, redistribution and commercial-use terms against the [provider documentation](https://tablearchive.dev/docs/introduction) and applicable license. Anonymous access alone does not establish those rights.

### Diagnostics

The tool compiles Ledger's [AnalyticsConsent](../../GameJournal/AnalyticsConsent.swift) unchanged with a separate test preference suite and a mock `AnalyticsSink`. Consent starts off. Only the checks opt in locally and then withdraw. The in-memory PostHog exception substitute receives a fixed error and exactly `provider=tablearchive`, `endpoint=items_suggest`, `error_category` (`rate_limited`, `transport`, `http` or `decoding`) and optional numeric `http_status`. The exception never includes an underlying error. The local comparison report is separate from telemetry. The tool links no production PostHog configuration and sends no test events.
