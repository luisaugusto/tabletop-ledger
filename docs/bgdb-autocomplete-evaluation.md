# GH-125 BGDB autocomplete evaluation

GH-125 specifies keyless `GET https://api.theboardgamedb.com/v1/suggest?q=…` and
anonymous ceilings of **60 requests per minute** and **250 requests per week per
IP**. The issue describes keyless use as noncommercial. Keep the evaluation
private and confirm licensing, attribution, caching, and quota terms that apply to
public use before choosing a provider. [API reference](https://docs.theboardgamedb.com/reference/) ·
[Autocomplete](https://docs.theboardgamedb.com/reference/operations/suggest_games/) ·
[Limits and caching](https://docs.theboardgamedb.com/guides/limits-and-caching/)

## Reproduce the prototype

1. Run the `GameJournal` scheme in **Debug** on a disposable iOS Simulator.
   Add `--bgdb-autocomplete-mock` to the local Run arguments for the offline
   harness. Choose **Comparison queries → Everdell** to see the local fixture
   and pick a suggestion. Try `zzqgh125noresult` and **Use typed name** to
   keep free text. The harness uses an empty synthetic journal and the
   selected name stays in memory.
2. For an authorized private evaluation, replace the mock argument with
   `--bgdb-autocomplete-live`. The **Comparison queries** menu submits one
   exact query at a time. Let each request finish before choosing the next.
   Entering text directly exercises debouncing. The regular journal opens
   when both arguments are absent.
3. Run `bash scripts/ci/foundation-tests.sh` for the offline regression
   checks. The test transport supplies the responses and the recorder checks
   the consent gate. The Simulator harness uses disabled analytics.

The client waits 350 ms for titles of at least three characters and uses a
five-second request timeout. The result list shows the first five names in
response order, including duplicate names that may represent distinct editions.
The displayed time covers the request and decoding, excluding the debounce.
Cache hits are labeled separately. The in-memory cache uses explicit
`Cache-Control: max-age` freshness, accounts for `Age`, and retains entries for
at most 60 seconds. It skips responses marked `no-store` or `no-cache`.

## Comparison record

Run each candidate once per query from a fresh launch on the same Simulator
and connection. Use the same debounce, timeout, top-five cutoff, and timing
boundary where the candidate supports them. Record the date, build, and any
settings or proxy differences. Make nine cold queries per provider with no
automatic retries. Honor any cooldown and stop the sampling run if quota or
authorization becomes uncertain.

Record up to five names in order, the one-based rank of the intended entry, any
edition or expansion ambiguity, and elapsed milliseconds. Mark a missing
intended entry as **miss**, a successful empty list as **empty**, and failed
requests by category. If identical names make the intended edition unclear,
mark its rank **ambiguous**.

| Query | Intended result or check | BGDB names, rank, ambiguity, ms | BGG names, rank, ambiguity, ms |
| --- | --- | --- | --- |
| Wingspan | Wingspan base game | Pending | Pending |
| Everdell | Everdell base game | Pending | Pending |
| Everdell: Newleaf | Newleaf expansion | Pending | Pending |
| Ticket to Ride: Europe | Europe edition | Pending | Pending |
| Vantage | Recent-title probe | Pending | Pending |
| Mü & More | Obscure-title probe, including accented text and an ampersand | Pending | Pending |
| everd | Partial prefix for Everdell | Pending | Pending |
| wingspn | Typo for Wingspan | Pending | Pending |
| zzqgh125noresult | Expected empty list | Pending | Pending |

## Offline findings

- The fixture kept two identical names in their original positions and omitted
  the sixth result. The no-match case left the typed name usable. A delayed
  response from the prior text could finish without replacing the new list.
- A mock 429 with a seven-second `Retry-After` blocked uncached lookups through
  the cooldown and produced one `rate_limited` diagnostic with status 429.
  An HTTP-date header and the 60-second default for a missing header also
  passed with the mock clock.
- The mock sink recorded offline and timeout as `transport`, HTTP 503 as
  `http`, and malformed JSON on HTTP 200 as `decoding`. Cancellation and
  an empty result produced zero diagnostics. The consent gate dropped failures
  before opt-in and after withdrawal.

Both live columns are pending because the worker cannot make external
requests and this checkout has no BGG candidate. Live response shape, ranking,
misses, ambiguity, latency, and current public-use terms still need verification.
Luis will choose a provider after the BGG decision.
