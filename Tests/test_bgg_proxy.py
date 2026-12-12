from concurrent.futures import ThreadPoolExecutor
from email.message import Message
import io
import json
from threading import Event
import unittest
from unittest.mock import patch
from urllib.error import HTTPError
from urllib.parse import parse_qs, urlsplit
from xml.etree.ElementTree import ParseError

from server import bgg_proxy


class ProxyTests(unittest.TestCase):
    def setUp(self):
        self.now = 0
        self.queries = []

    def proxy(self, cache_ttl=0, fetch=None):
        return bgg_proxy.SearchProxy(fetch or self.fetch, interval=2, cache_ttl=cache_ttl, clock=lambda: self.now)

    def fetch(self, query):
        self.queries.append(query)
        return [{"id": 91, "title": query, "year": 2024}]

    def request(self, proxy, payload, **overrides):
        raw = payload if isinstance(payload, bytes) else json.dumps(payload).encode()
        environ = {
            "REQUEST_METHOD": "POST", "PATH_INFO": "/search", "CONTENT_TYPE": "application/json",
            "CONTENT_LENGTH": str(len(raw)), "wsgi.input": io.BytesIO(raw),
        }
        environ.update(overrides)
        result = {}

        def respond(status, headers):
            result.update(status=int(status.split()[0]), headers=dict(headers))

        result["body"] = json.loads(b"".join(proxy(environ, respond)))
        return result

    def test_anonymous_query_returns_only_catalog_fields(self):
        result = self.request(self.proxy(), {"query": "  Paper & Rain? 紙  "})
        self.assertEqual(result["status"], 200)
        self.assertEqual(result["headers"]["Cache-Control"], "no-store")
        self.assertEqual(self.queries, ["Paper & Rain? 紙"])
        self.assertEqual(result["body"], {"results": [{"id": 91, "title": "Paper & Rain? 紙", "year": 2024}]})

    def test_rejects_non_title_requests_before_upstream(self):
        proxy = self.proxy()
        for payload in [b"{", {"query": " "}, {"query": ["Paper"]}, {"query": "a" * 161},
                        {"query": "a\0b"}, {"query": "\ud800"}, b" " * 2049,
                        {"query": "Paper", "player": "Synthetic player"}]:
            with self.subTest(payload=repr(payload)[:80]):
                self.assertEqual(self.request(proxy, payload)["status"], 400)
        self.assertEqual(self.request(proxy, {"query": "Paper"}, QUERY_STRING="game=Paper")["status"], 400)
        self.assertEqual(self.request(proxy, {"query": "Paper"}, REQUEST_METHOD="GET")["status"], 405)
        self.assertEqual(self.request(proxy, {"query": "Paper"}, PATH_INFO="/anything")["status"], 404)
        self.assertEqual(self.queries, [])

    def test_upstream_spacing_and_cache_expiry(self):
        proxy = self.proxy(cache_ttl=5)
        first = self.request(proxy, {"query": "Paper"})
        self.now = 0.5
        self.assertEqual(self.request(proxy, {"query": "Paper"}), first)
        limited = self.request(proxy, {"query": "Rain"})
        self.assertEqual((limited["status"], limited["headers"]["Retry-After"]), (429, "2"))
        self.now = 2
        self.assertEqual(self.request(proxy, {"query": "Rain"})["status"], 200)
        self.now = 5
        self.assertEqual(self.request(proxy, {"query": "Paper"}), first)
        self.assertEqual(self.queries, ["Paper", "Rain", "Paper"])

    def test_cache_can_be_disabled_and_caches_successful_empty_responses(self):
        proxy = self.proxy()
        self.request(proxy, {"query": "Paper"})
        self.now = 2
        self.request(proxy, {"query": "Paper"})
        self.assertEqual(self.queries, ["Paper", "Paper"])
        proxy = self.proxy(cache_ttl=5, fetch=lambda query: [])
        first = self.request(proxy, {"query": "Paper"})
        self.assertEqual(first["body"], {"results": []})
        self.assertEqual(self.request(proxy, {"query": "Paper"}), first)

    @patch.object(bgg_proxy, "MAX_CACHE_ENTRIES", 2)
    def test_cache_limits_memory_and_evicts_least_recently_used_query(self):
        proxy = self.proxy(cache_ttl=100)
        for query in ["A", "B", "A", "C", "A", "B"]:
            self.now += 2
            self.assertEqual(self.request(proxy, {"query": query})["status"], 200)
        self.assertEqual(self.queries, ["A", "B", "C", "B"])

    def test_upstream_backoff_and_failure_are_not_cached(self):
        def fetch(query):
            self.queries.append(query)
            if len(self.queries) == 1:
                raise bgg_proxy.RateLimited(10)
            if len(self.queries) == 2:
                raise bgg_proxy.UpstreamUnavailable
            return []

        proxy = self.proxy(cache_ttl=100, fetch=fetch)
        result = self.request(proxy, {"query": "A"})
        self.assertEqual((result["status"], result["headers"]["Retry-After"]), (429, "10"))
        self.now = 9
        self.assertEqual(self.request(proxy, {"query": "B"})["status"], 429)
        self.now = 10
        self.assertEqual(self.request(proxy, {"query": "A"})["status"], 503)
        self.now = 12
        self.assertEqual(self.request(proxy, {"query": "A"})["body"], {"results": []})
        self.assertEqual(self.queries, ["A", "A", "A"])

    def test_concurrent_searches_share_the_upstream_limit(self):
        started, release = Event(), Event()

        def fetch(query):
            started.set()
            self.assertTrue(release.wait(3))
            return []

        proxy = self.proxy(fetch=fetch)
        with ThreadPoolExecutor() as pool:
            pending = pool.submit(self.request, proxy, {"query": "A"})
            try:
                self.assertTrue(started.wait(3))
                self.now = 3
                self.assertEqual(self.request(proxy, {"query": "B"})["status"], 429)
            finally:
                release.set()
            self.assertEqual(pending.result(timeout=3)["status"], 200)


class UpstreamTests(unittest.TestCase):
    def test_bgg_request_uses_fixed_https_and_server_side_authentication(self):
        class Response(io.BytesIO):
            status = 200

        class Opener:
            def open(self, request, *, timeout):
                self.request = request
                self.timeout = timeout
                return Response(b"<items />")

        opener = Opener()
        self.assertEqual(bgg_proxy.fetch_results("Paper & Rain? 紙", "synthetic-token", opener), [])
        url = urlsplit(opener.request.full_url)
        self.assertEqual((url.scheme, url.netloc, url.path), ("https", "boardgamegeek.com", "/xmlapi2/search"))
        self.assertEqual(parse_qs(url.query), {"query": ["Paper & Rain? 紙"], "type": ["boardgame"]})
        self.assertEqual(opener.request.get_header("Authorization"), "Bearer synthetic-token")
        self.assertGreater(opener.timeout, 0)

    def test_xml_keeps_distinct_editions_and_optional_years(self):
        results = bgg_proxy.parse_results(b"""<items total="5">
            <item type="boardgame" id="42"><name type="alternate" value="Alt" />
                <name type="primary" value="Cloud &amp; Copper" /><yearpublished value="2015" /></item>
            <item type="boardgame" id="43"><name type="primary" value="Cloud &amp; Copper" /></item>
            <item type="boardgame" id="42"><name type="primary" value="Duplicate" /></item>
            <item type="boardgame" id="44"><name type="primary" value="Cloud Builder" />
                <yearpublished value="0" /></item>
            <item type="boardgameexpansion" id="45"><name type="primary" value="An expansion" /></item>
        </items>""")
        self.assertEqual(results, [
            {"id": 42, "title": "Cloud & Copper", "year": 2015},
            {"id": 43, "title": "Cloud & Copper"},
            {"id": 44, "title": "Cloud Builder"},
        ])
        with self.assertRaises(ParseError):
            bgg_proxy.parse_results(b"<items>")
        with self.assertRaises(bgg_proxy.UpstreamUnavailable):
            bgg_proxy.parse_results(b"<errors />")

    def test_bgg_rate_limit_honors_retry_after(self):
        class Opener:
            def open(self, request, *, timeout):
                headers = Message()
                headers["Retry-After"] = "15"
                raise HTTPError(request.full_url, 429, "rate limited", headers, io.BytesIO())

        with self.assertRaises(bgg_proxy.RateLimited) as limited:
            bgg_proxy.fetch_results("Paper", "synthetic-token", Opener())
        self.assertEqual(limited.exception.seconds, 15)
