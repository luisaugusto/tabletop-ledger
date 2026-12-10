# BoardGameGeek catalog search

The editor looks up the trimmed game title while the game-name field has focus. A search sends the title to the Tabletop Ledger proxy without a Tabletop Ledger login. The journal stores the optional selected BoardGameGeek ID with the session. Dates, players, scores, photos, and notes stay in the journal.

## Before enabling live search

1. Verify the app registration and XML API approval, permitted caching and rate limits, and the current attribution terms for this app. [BoardGameGeek XML API guide](https://boardgamegeek.com/using_the_xml_api)
2. Run the proxy with those limits and keep the API token in the server's secret store. Use the approved official Powered by BGG asset in `GameJournal/Assets.xcassets` as the `PoweredByBGG` image set. Verify that the bundled asset is legible below the panel and that tapping it opens BoardGameGeek.
3. Set `BOARDGAMEGEEK_SEARCH_URL` for the app build to the deployed HTTPS `/search` endpoint. Live search requires both a valid endpoint and the bundled badge. Check the public flow and permitted request volume before rollout.

## Proxy

`server.bgg_proxy:create_application()` is a Python WSGI application with no dependencies beyond the standard library. For a deployment with Gunicorn, use a single threaded worker behind the HTTPS ingress.

```sh
gunicorn --bind 127.0.0.1:8080 --workers 1 --threads 8 'server.bgg_proxy:create_application()'
```

- `BGG_API_TOKEN` supplies the approved bearer token. Only the proxy uses it, over HTTPS to the fixed BoardGameGeek XML API search endpoint.
- `BGG_MIN_REQUEST_INTERVAL_SECONDS` gives the required minimum spacing between upstream requests. Use an interval that respects all approved quotas. The proxy allows one upstream search at a time and honors `Retry-After` when BoardGameGeek throttles it.
- `BGG_CACHE_TTL_SECONDS` gives the permitted lifetime of an in-memory cached response. The default is `0`, which disables caching. Use the approved TTL for successful results, including empty lists, if permitted.

The process shares rate limiting and its bounded cache across threads. Keep one proxy process across the deployment unless a shared upstream limiter covers every instance. At the HTTPS ingress, apply per-client request limits and cap search bodies at 2 KiB. Configure logging to omit body contents and authentication headers.

The endpoint accepts `POST /search` with `Content-Type: application/json` and a single field such as `{"query":"Paper Lantern Vale"}`. A `200` response contains `{"results":[{"id":42,"title":"Paper Lantern Vale","year":2024}]}`. The result list contains up to six games, and `year` is optional. Empty results use `{"results":[]}`. Throttling returns `429`, upstream failures return `503`, and all responses use `Cache-Control: no-store`.
