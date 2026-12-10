"""WSGI endpoint for anonymous BoardGameGeek title search."""

from collections import OrderedDict
from email.utils import parsedate_to_datetime
from http.client import HTTPException
import json
import math
import os
from threading import Lock
import time
from urllib.error import HTTPError
from urllib.parse import urlencode
from urllib.request import HTTPRedirectHandler, ProxyHandler, Request, build_opener
from xml.etree import ElementTree


BGG_SEARCH_URL = "https://boardgamegeek.com/xmlapi2/search"
MAX_REQUEST_BYTES = 2048
MAX_TITLE_LENGTH = 160
MAX_UPSTREAM_BYTES = 1024 * 1024
MAX_RESULTS = 6
MAX_CACHE_ENTRIES = 256


class RateLimited(Exception):
    def __init__(self, seconds):
        self.seconds = max(1, math.ceil(seconds))


class UpstreamUnavailable(Exception):
    pass


class RejectRedirects(HTTPRedirectHandler):
    def redirect_request(self, request, response, code, message, headers, new_url):
        return None


def retry_delay(value):
    if value:
        value = value.strip()
        if len(value) <= 10 and value.isascii() and value.isdecimal():
            return int(value)
        try:
            return parsedate_to_datetime(value).timestamp() - time.time()
        except (ValueError, OverflowError, OSError):
            pass
    return 60


def parse_results(data):
    root = ElementTree.fromstring(data)
    if root.tag != "items":
        raise UpstreamUnavailable
    results = []
    seen = set()
    for item in root.findall("item"):
        if item.get("type") != "boardgame":
            continue
        try:
            item_id = int(item.get("id", ""))
        except ValueError:
            continue
        name = item.find("name[@type='primary']")
        if name is None:
            name = item.find("name")
        title = name.get("value", "").strip() if name is not None else ""
        if item_id <= 0 or not title or item_id in seen:
            continue
        seen.add(item_id)
        match = {"id": item_id, "title": title}
        year = item.find("yearpublished")
        if year is not None:
            try:
                published = int(year.get("value", ""))
                if published != 0:
                    match["year"] = published
            except ValueError:
                pass
        results.append(match)
        if len(results) == MAX_RESULTS:
            break
    return results


def fetch_results(query, token, opener):
    parameters = urlencode({"query": query, "type": "boardgame"})
    request = Request(f"{BGG_SEARCH_URL}?{parameters}", headers={
        "Accept": "application/xml",
        "Authorization": f"Bearer {token}",
        "User-Agent": "Tabletop Ledger catalog proxy",
    })
    try:
        with opener.open(request, timeout=5) as response:
            if response.status != 200:
                raise UpstreamUnavailable
            data = response.read(MAX_UPSTREAM_BYTES + 1)
        if len(data) > MAX_UPSTREAM_BYTES:
            raise UpstreamUnavailable
        return parse_results(data)
    except HTTPError as error:
        with error:
            retry_after = error.headers.get("Retry-After")
            if error.code == 429 or (error.code == 503 and retry_after):
                raise RateLimited(retry_delay(retry_after)) from None
        raise UpstreamUnavailable from None
    except (OSError, HTTPException, ElementTree.ParseError):
        raise UpstreamUnavailable from None


class SearchProxy:
    def __init__(self, fetch, *, interval, cache_ttl, clock=time.monotonic):
        if not math.isfinite(interval) or interval <= 0:
            raise ValueError("BGG_MIN_REQUEST_INTERVAL_SECONDS must be positive and finite")
        if not math.isfinite(cache_ttl) or cache_ttl < 0:
            raise ValueError("BGG_CACHE_TTL_SECONDS must be nonnegative and finite")
        self.fetch = fetch
        self.interval = interval
        self.cache_ttl = cache_ttl
        self.clock = clock
        self.cache = OrderedDict()
        self.next_upstream_at = float("-inf")
        self.upstream_busy = False
        self.lock = Lock()

    def search(self, query):
        with self.lock:
            now = self.clock()
            cached = self.cache.get(query)
            if cached is not None:
                expires, results = cached
                if now < expires:
                    self.cache.move_to_end(query)
                    return results
                del self.cache[query]
            if self.upstream_busy or now < self.next_upstream_at:
                raise RateLimited(self.next_upstream_at - now)
            self.next_upstream_at = now + self.interval
            self.upstream_busy = True

        try:
            results = self.fetch(query)
            if self.cache_ttl:
                with self.lock:
                    self.cache[query] = (self.clock() + self.cache_ttl, results)
                    if len(self.cache) > MAX_CACHE_ENTRIES:
                        self.cache.popitem(last=False)
            return results
        except RateLimited as error:
            with self.lock:
                self.next_upstream_at = max(self.next_upstream_at, self.clock() + error.seconds)
            raise
        finally:
            with self.lock:
                self.upstream_busy = False

    def __call__(self, environ, start_response):
        headers = [("Content-Type", "application/json"), ("Cache-Control", "no-store")]

        def reply(status, payload):
            body = json.dumps(payload, ensure_ascii=True).encode("utf-8")
            headers.append(("Content-Length", str(len(body))))
            start_response(status, headers)
            return [body]

        if environ.get("PATH_INFO") != "/search":
            return reply("404 Not Found", {"error": "Not found"})
        if environ.get("REQUEST_METHOD") != "POST":
            headers.append(("Allow", "POST"))
            return reply("405 Method Not Allowed", {"error": "Use POST"})

        try:
            query = read_query(environ)
        except (OSError, ValueError, RecursionError):
            return reply("400 Bad Request", {"error": "Send a nonempty game title query"})

        try:
            return reply("200 OK", {"results": self.search(query)})
        except RateLimited as error:
            headers.append(("Retry-After", str(error.seconds)))
            return reply("429 Too Many Requests", {"error": "Search rate limited"})
        except UpstreamUnavailable:
            return reply("503 Service Unavailable", {"error": "BoardGameGeek is unavailable"})


def read_query(environ):
    content_type = environ.get("CONTENT_TYPE", "").split(";", 1)[0].strip().lower()
    length = int(environ.get("CONTENT_LENGTH", "0"))
    if environ.get("QUERY_STRING") or content_type != "application/json" or not 0 < length <= MAX_REQUEST_BYTES:
        raise ValueError
    payload = json.loads(environ["wsgi.input"].read(length).decode("utf-8"))
    if not isinstance(payload, dict) or set(payload) != {"query"} or not isinstance(payload["query"], str):
        raise ValueError
    query = payload["query"].strip()
    if not 0 < len(query) <= MAX_TITLE_LENGTH or any(ord(character) < 32 or ord(character) == 127 for character in query):
        raise ValueError
    # JSON accepts escaped lone surrogates, which cannot be encoded in the upstream query.
    query.encode("utf-8")
    return query


def create_application():
    token = os.environ.get("BGG_API_TOKEN", "").strip()
    if not token or any(not 33 <= ord(character) <= 126 for character in token):
        raise RuntimeError("Configure the approved BoardGameGeek API token on the server")
    interval = float(os.environ.get("BGG_MIN_REQUEST_INTERVAL_SECONDS", "0"))
    cache_ttl = float(os.environ.get("BGG_CACHE_TTL_SECONDS", "0"))
    opener = build_opener(ProxyHandler({}), RejectRedirects())
    return SearchProxy(lambda query: fetch_results(query, token, opener), interval=interval, cache_ttl=cache_ttl)
