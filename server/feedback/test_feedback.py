#!/usr/bin/env python3
"""Проверки приёма отзывов: python3 server/feedback/test_feedback.py

Поднимает сервер на 127.0.0.1 со своей временной папкой данных. Перед
сервером нет прокси, поэтому тесты сами дописывают в X-Forwarded-For правый
адрес — то, что на бою делает Traefik.
"""

import base64
import http.client
import json
import os
import socket
import sys
import tempfile
import threading
import time
import unittest

_TMP = tempfile.TemporaryDirectory()
os.environ["FEEDBACK_DATA"] = _TMP.name
os.environ["FEEDBACK_READ_IDLE"] = "1"
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import feedback  # noqa: E402

ZIP = b"PK\x03\x04" + b"\x00" * 200


class Pure(unittest.TestCase):
    def setUp(self):
        feedback._hits.clear()

    def test_client_ip_takes_what_the_proxy_appended(self):
        self.assertEqual(feedback.client_ip("1.2.3.4, 9.9.9.9", "172.18.0.2"), "9.9.9.9")
        self.assertEqual(feedback.client_ip("9.9.9.9", "172.18.0.2"), "9.9.9.9")
        self.assertEqual(feedback.client_ip("", "172.18.0.2"), "172.18.0.2")
        self.assertEqual(feedback.client_ip("1.2.3.4,", "172.18.0.2"), "172.18.0.2")

    def test_per_address_window(self):
        now = 1_000_000.0
        for _ in range(feedback.PER_IP_MAX):
            self.assertFalse(feedback.rate_limited("a", now))
        self.assertTrue(feedback.rate_limited("a", now))
        self.assertFalse(feedback.rate_limited("b", now))
        self.assertFalse(feedback.rate_limited("a", now + feedback.PER_IP_WINDOW + 1))

    def test_refused_addresses_leave_no_keys(self):
        now = 1_000_000.0
        for i in range(1000):
            self.assertTrue(feedback.rate_limited("x%d" % i, now, stored_today=feedback.GLOBAL_DAY_MAX))
        self.assertEqual(len(feedback._hits), 0)

    def test_stale_addresses_are_swept(self):
        now = 1_000_000.0
        for i in range(50):
            feedback.rate_limited("old%d" % i, now)
        self.assertEqual(len(feedback._hits), 50)
        feedback.rate_limited("fresh", now + 86400 + 5)
        self.assertEqual(list(feedback._hits), ["fresh"])

    def test_global_day_limit_counts_memory_and_database(self):
        now = 1_000_000.0
        for i in range(feedback.GLOBAL_DAY_MAX):
            self.assertFalse(feedback.rate_limited("m%d" % i, now))
        self.assertTrue(feedback.rate_limited("one-more", now))
        self.assertLessEqual(len(feedback._hits), feedback.GLOBAL_DAY_MAX)

    def test_body_deadline_grows_with_size(self):
        small = feedback.body_deadline_seconds(100 * 1024)
        large = feedback.body_deadline_seconds(feedback.MAX_BODY)
        self.assertLess(small, 120)
        self.assertGreater(large, 20 * 60)

    def test_clean_drops_control_characters_and_stops_at_the_limit(self):
        self.assertEqual(feedback.clean("а\x00б\x1b\n\tв", 100), "аб\n\tв")
        self.assertEqual(feedback.clean("\x00" * 5 + "абвг", 3), "абв")
        self.assertEqual(feedback.clean(["не строка"], 10), "")

        class Watched(str):
            read = 0

            def __iter__(self):
                for ch in super().__iter__():
                    Watched.read += 1
                    yield ch

        self.assertEqual(len(feedback.clean(Watched("ж" * 100_000), 8000)), 8000)
        self.assertLess(Watched.read, 8002)            # остальное не разбирается вовсе


class Live(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        os.makedirs(feedback.REPORTS, mode=0o700, exist_ok=True)
        feedback.SALT = feedback.salt()
        feedback.db().close()
        cls.server = feedback.Server(("127.0.0.1", 0), feedback.Handler)
        cls.port = cls.server.server_address[1]
        threading.Thread(target=cls.server.serve_forever, daemon=True).start()

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()
        cls.server.server_close()

    def setUp(self):
        feedback._hits.clear()
        with feedback.db() as conn:
            conn.execute("DELETE FROM reports")

    def post(self, payload, proxy_saw="203.0.113.7", forged=None, raw=None):
        body = raw if raw is not None else json.dumps(payload).encode()
        header = proxy_saw if forged is None else "%s, %s" % (forged, proxy_saw)
        conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=10)
        conn.request("POST", "/api/feedback", body,
                     {"Content-Type": "application/json", "X-Forwarded-For": header})
        response = conn.getresponse()
        data = json.loads(response.read() or b"{}")
        conn.close()
        return response.status, data

    def rows(self):
        with feedback.db() as conn:
            return conn.execute("SELECT * FROM reports ORDER BY id").fetchall()

    def test_report_with_archive_is_stored(self):
        status, data = self.post({"kind": "problem", "text": "не вставилось",
                                  "attachment": base64.b64encode(ZIP).decode()})
        self.assertEqual(status, 200)
        row = self.rows()[0]
        self.assertEqual((row["id"], row["attachment_bytes"]), (data["id"], len(ZIP)))
        with open(os.path.join(feedback.REPORTS, str(data["id"]), "report.zip"), "rb") as fh:
            self.assertEqual(fh.read(), ZIP)

    def test_forged_forwarded_for_does_not_reset_the_limit(self):
        codes = [self.post({"kind": "nonsense"}, forged="10.0.0.%d" % i)[0]
                 for i in range(feedback.PER_IP_MAX + 1)]
        self.assertEqual(codes, [400] * feedback.PER_IP_MAX + [429])
        self.assertEqual(len(feedback._hits), 1)

    def test_day_limit_survives_a_restart(self):
        with feedback.db() as conn:
            now = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
            conn.executemany("INSERT INTO reports (created_at, kind, text) VALUES (?, 'idea', 'x')",
                             [(now,)] * feedback.GLOBAL_DAY_MAX)
        self.assertEqual(self.post({"kind": "idea", "text": "ещё одна"})[0], 429)

    def test_full_storage_refuses_the_archive_but_takes_the_text(self):
        saved = feedback.MAX_TOTAL_ATTACHMENTS
        feedback.MAX_TOTAL_ATTACHMENTS = len(ZIP) + 10
        try:
            archive = base64.b64encode(ZIP).decode()
            self.assertEqual(self.post({"kind": "problem", "text": "1", "attachment": archive})[0], 200)
            status, data = self.post({"kind": "problem", "text": "2", "attachment": archive})
            self.assertEqual(status, 507)
            self.assertEqual(self.post({"kind": "problem", "text": "3"})[0], 200)
            self.assertEqual([r["text"] for r in self.rows()], ["1", "3"])
        finally:
            feedback.MAX_TOTAL_ATTACHMENTS = saved

    def test_silent_body_is_dropped_and_frees_the_slot(self):
        sock = socket.create_connection(("127.0.0.1", self.port), timeout=10)
        sock.sendall(b"POST /api/feedback HTTP/1.1\r\nHost: x\r\nX-Forwarded-For: 203.0.113.50\r\n"
                     b"Content-Length: 5000\r\n\r\n{\"kind\"")
        started = time.monotonic()
        self.assertEqual(sock.recv(100), b"")          # сервер закрыл, ничего не ответив
        self.assertLess(time.monotonic() - started, 5)
        sock.close()
        self.assertEqual(self.rows(), [])
        self.assertEqual(feedback._in_flight, set())
        self.assertEqual(self.post({"kind": "idea", "text": "после"}, proxy_saw="203.0.113.50")[0], 200)

    def test_second_body_from_the_same_address_waits_its_turn(self):
        sock = socket.create_connection(("127.0.0.1", self.port), timeout=10)
        sock.sendall(b"POST /api/feedback HTTP/1.1\r\nHost: x\r\nX-Forwarded-For: 203.0.113.60\r\n"
                     b"Content-Length: 5000\r\n\r\n{")
        time.sleep(0.2)
        self.assertEqual(self.post({"kind": "idea", "text": "вторая"}, proxy_saw="203.0.113.60")[0], 429)
        self.assertEqual(self.post({"kind": "idea", "text": "чужая"}, proxy_saw="203.0.113.61")[0], 200)
        sock.close()

    def test_silent_headers_are_dropped(self):
        sock = socket.create_connection(("127.0.0.1", self.port), timeout=10)
        sock.sendall(b"POST /api/feedback HTTP/1.1\r\nHost: x\r\n")
        started = time.monotonic()
        self.assertEqual(sock.recv(100), b"")
        self.assertLess(time.monotonic() - started, 5)
        sock.close()

    def test_connections_over_the_cap_get_503(self):
        held = [socket.create_connection(("127.0.0.1", self.port), timeout=10)
                for _ in range(feedback.MAX_CONNECTIONS)]
        time.sleep(0.2)
        extra = socket.create_connection(("127.0.0.1", self.port), timeout=10)
        self.assertTrue(extra.recv(100).startswith(b"HTTP/1.0 503"))
        extra.close()
        for sock in held:
            sock.close()
        time.sleep(1.5)                                # потоки заметили простой и вышли
        self.assertEqual(self.post({"kind": "idea", "text": "снова можно"})[0], 200)

    def test_dense_json_is_refused_before_parsing(self):
        parsed = []
        original = feedback.json.loads
        feedback.json.loads = lambda body: parsed.append(len(body)) or original(body)
        try:
            for item in (b"{}", b"[]"):
                bomb = b'{"kind":"idea","text":"x","a":[' + b",".join([item] * 1_000_000) + b"]}"
                conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=10)
                conn.request("POST", "/api/feedback", bomb, {"X-Forwarded-For": "203.0.113.80"})
                self.assertEqual(conn.getresponse().status, 400)
                conn.close()
        finally:
            feedback.json.loads = original
        self.assertEqual(parsed, [])
        self.assertEqual(self.rows(), [])
        self.assertEqual(feedback._in_flight, set())
        self.assertEqual(self.post({"kind": "idea", "text": "после"}, proxy_saw="203.0.113.80")[0], 200)

    def test_deep_nesting_does_not_kill_the_server(self):
        for depth in (10_000, 99_000):
            raw = b'{"kind":"idea","text":' + b"[" * depth + b"]" * depth + b"}"
            feedback._hits.clear()
            self.assertEqual(self.post(None, raw=raw)[0], 400)
        feedback._hits.clear()
        self.assertEqual(self.post({"kind": ["idea"], "text": "a"})[0], 400)
        feedback._hits.clear()
        self.assertEqual(self.post({"kind": "idea", "text": "после них"})[0], 200)

    def test_two_large_bodies_are_parsed_one_after_another(self):
        self.assertLessEqual(feedback.MAX_BODIES, 2)
        guard, running, peak = threading.Lock(), [0], [0]
        original = feedback.store

        def watched(payload, ip_hash):
            with guard:
                running[0] += 1
                peak[0] = max(peak[0], running[0])
            time.sleep(0.3)                            # второй за это время успевает дойти
            try:
                return original(payload, ip_hash)
            finally:
                with guard:
                    running[0] -= 1

        feedback.store = watched
        codes = []
        try:
            raw = json.dumps({"kind": "idea", "text": "\U0001F600" + "a" * 1_000_000}, ensure_ascii=False).encode()
            senders = [threading.Thread(target=lambda ip=ip: codes.append(self.post(None, proxy_saw=ip, raw=raw)[0]))
                       for ip in ("203.0.113.90", "203.0.113.91")]
            for sender in senders:
                sender.start()
            for sender in senders:
                sender.join()
        finally:
            feedback.store = original
        self.assertEqual(codes, [200, 200])
        self.assertEqual(peak[0], 1)

    def test_honest_text_of_any_kind_is_accepted(self):
        self.assertEqual(self.post({"kind": "idea", "text": "," * 8000})[0], 200)
        # Кириллица без \u-последовательностей, как её шлёт приложение.
        long = json.dumps({"kind": "problem", "text": "ж" * 3_000_000}, ensure_ascii=False).encode()
        self.assertEqual(self.post(None, raw=long)[0], 200)
        self.assertEqual([len(r["text"]) for r in self.rows()], [8000, 8000])

    def test_oversized_and_wrong_path(self):
        conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=10)
        conn.request("POST", "/api/feedback", headers={"Content-Length": str(feedback.MAX_BODY + 1)})
        self.assertEqual(conn.getresponse().status, 413)
        conn.close()
        conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=10)
        conn.request("GET", "/api/feedback/health")
        self.assertEqual(conn.getresponse().status, 200)
        conn.close()


if __name__ == "__main__":
    unittest.main(verbosity=1)
