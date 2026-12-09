#!/usr/bin/env python3
"""Приём отзывов Dictor: проблемы и идеи из окна «Сообщить о проблеме».

Один файл, только стандартная библиотека. Две роли:

  python3 feedback.py serve              — HTTP-приём (контейнер dictor-feedback)
  python3 feedback.py list [--all]       — список отчётов (по умолчанию — не закрытые)
  python3 feedback.py show ID            — отчёт целиком
  python3 feedback.py status ID STATUS [заметка]
                                         — new / seen / fixed / wontfix / idea-later
  python3 feedback.py path ID            — путь к архиву отчёта (для scp)

Адрес приёма открыт всем: приложение публичное, и никакой «секрет» в нём
не настоящий. Поэтому всё, что пришло, — недоверенные данные: размер и
частота ограничены, архив сохраняется как есть и никогда не распаковывается
здесь, база и файлы лежат вне веб-корня. Сырой IP не хранится — только
солёный хеш для ограничения частоты.
"""

import base64
import datetime as dt
import hashlib
import json
import os
import secrets
import sqlite3
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

DATA = os.environ.get("FEEDBACK_DATA", "/data")
DB_PATH = os.path.join(DATA, "feedback.sqlite")
REPORTS = os.path.join(DATA, "reports")
PORT = int(os.environ.get("FEEDBACK_PORT", "8080"))

MAX_BODY = 12 * 1024 * 1024          # весь JSON с архивом в base64
MAX_ATTACHMENT = 8 * 1024 * 1024     # архив после декодирования
LIMITS = {
    "text": 8000, "contact": 200, "version": 40, "build": 20, "os": 120,
    "summary": 6000, "language": 8,
}
KINDS = {"problem", "idea"}
STATUSES = {"new", "seen", "fixed", "wontfix", "idea-later"}
PER_IP_WINDOW = 600                  # 10 минут
PER_IP_MAX = 5
PER_IP_DAY_MAX = 30
GLOBAL_DAY_MAX = 300

_lock = threading.Lock()
_hits: dict[str, list[float]] = {}
_day_hits: list[float] = []


def salt() -> bytes:
    path = os.path.join(DATA, "ip-salt")
    if not os.path.exists(path):
        with open(path, "wb") as fh:
            fh.write(secrets.token_bytes(32))
        os.chmod(path, 0o600)
    with open(path, "rb") as fh:
        return fh.read()


def db() -> sqlite3.Connection:
    conn = sqlite3.connect(DB_PATH, timeout=10)
    conn.row_factory = sqlite3.Row
    conn.execute("""
        CREATE TABLE IF NOT EXISTS reports (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            created_at TEXT NOT NULL,
            kind TEXT NOT NULL,
            text TEXT NOT NULL,
            contact TEXT NOT NULL DEFAULT '',
            version TEXT NOT NULL DEFAULT '',
            build TEXT NOT NULL DEFAULT '',
            os TEXT NOT NULL DEFAULT '',
            language TEXT NOT NULL DEFAULT '',
            summary TEXT NOT NULL DEFAULT '',
            attachment_bytes INTEGER NOT NULL DEFAULT 0,
            ip_hash TEXT NOT NULL DEFAULT '',
            status TEXT NOT NULL DEFAULT 'new',
            note TEXT NOT NULL DEFAULT ''
        )""")
    return conn


def rate_limited(ip_hash: str, now: float) -> bool:
    with _lock:
        day_ago = now - 86400
        _day_hits[:] = [t for t in _day_hits if t > day_ago]
        hits = [t for t in _hits.get(ip_hash, []) if t > day_ago]
        _hits[ip_hash] = hits
        recent = [t for t in hits if t > now - PER_IP_WINDOW]
        if len(recent) >= PER_IP_MAX or len(hits) >= PER_IP_DAY_MAX or len(_day_hits) >= GLOBAL_DAY_MAX:
            return True
        hits.append(now)
        _day_hits.append(now)
        return False


def clean(value, limit: int) -> str:
    if not isinstance(value, str):
        return ""
    # Управляющие символы, кроме перевода строки и табуляции, — вон.
    text = "".join(ch for ch in value if ch in "\n\t" or ch >= " ")
    return text[:limit]


def store(payload: dict, ip_hash: str) -> int:
    kind = payload.get("kind")
    if kind not in KINDS:
        raise ValueError("kind")
    text = clean(payload.get("text"), LIMITS["text"]).strip()
    attachment = b""
    raw = payload.get("attachment")
    if raw:
        if not isinstance(raw, str) or len(raw) > MAX_ATTACHMENT * 4 // 3 + 16:
            raise ValueError("attachment")
        attachment = base64.b64decode(raw, validate=True)
        if len(attachment) > MAX_ATTACHMENT or not attachment.startswith(b"PK\x03\x04"):
            raise ValueError("attachment")
    if not text and not attachment:
        raise ValueError("empty")
    fields = {k: clean(payload.get(k), LIMITS[k]) for k in ("contact", "version", "build", "os", "summary", "language")}
    created = dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    with db() as conn:
        cur = conn.execute(
            "INSERT INTO reports (created_at, kind, text, contact, version, build, os, language, summary,"
            " attachment_bytes, ip_hash) VALUES (?,?,?,?,?,?,?,?,?,?,?)",
            (created, kind, text, fields["contact"], fields["version"], fields["build"], fields["os"],
             fields["language"], fields["summary"], len(attachment), ip_hash))
        report_id = cur.lastrowid
    if attachment:
        folder = os.path.join(REPORTS, str(report_id))
        os.makedirs(folder, mode=0o700, exist_ok=True)
        path = os.path.join(folder, "report.zip")
        with open(path, "wb") as fh:
            fh.write(attachment)
        os.chmod(path, 0o600)
    return report_id


class Handler(BaseHTTPRequestHandler):
    server_version = "dictor-feedback"
    sys_version = ""

    def log_message(self, fmt, *args):  # без IP в журнале контейнера
        sys.stderr.write("%s %s\n" % (time.strftime("%H:%M:%S"), fmt % args))

    def reply(self, code: int, body: dict):
        data = json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        if self.path.rstrip("/") == "/api/feedback/health":
            return self.reply(200, {"ok": True})
        self.reply(404, {"error": "not found"})

    def do_POST(self):
        if self.path.rstrip("/") != "/api/feedback":
            return self.reply(404, {"error": "not found"})
        try:
            length = int(self.headers.get("Content-Length", "0"))
        except ValueError:
            length = 0
        if length <= 0 or length > MAX_BODY:
            return self.reply(413, {"error": "too large"})
        forwarded = self.headers.get("X-Forwarded-For", "").split(",")[0].strip()
        ip = forwarded or self.client_address[0]
        ip_hash = hashlib.sha256(SALT + ip.encode()).hexdigest()[:16]
        if rate_limited(ip_hash, time.time()):
            return self.reply(429, {"error": "too many reports, try later"})
        try:
            payload = json.loads(self.rfile.read(length))
            if not isinstance(payload, dict):
                raise ValueError("payload")
            report_id = store(payload, ip_hash)
        except (ValueError, json.JSONDecodeError, base64.binascii.Error) as exc:
            return self.reply(400, {"error": "bad report", "field": str(exc)[:40]})
        sys.stderr.write("report %d stored (%s)\n" % (report_id, payload.get("kind")))
        self.reply(200, {"id": report_id})


def cmd_list(show_all: bool):
    query = "SELECT * FROM reports" + ("" if show_all else " WHERE status IN ('new','seen')") + " ORDER BY id DESC"
    with db() as conn:
        rows = conn.execute(query).fetchall()
    if not rows:
        print("Отчётов нет.")
    for r in rows:
        first = (r["text"].splitlines() or [""])[0][:90]
        att = f" +архив {max(1, r['attachment_bytes'] // 1024)} КБ" if r["attachment_bytes"] else ""
        print(f"#{r['id']} {r['created_at']} [{r['status']}] {r['kind']} v{r['version']} ({r['build']}){att}"
              f"{' — ' + r['contact'] if r['contact'] else ''}\n    {first}")


def cmd_show(report_id: int):
    with db() as conn:
        r = conn.execute("SELECT * FROM reports WHERE id=?", (report_id,)).fetchone()
    if not r:
        sys.exit(f"нет отчёта #{report_id}")
    for key in r.keys():
        if key in ("text", "summary", "ip_hash"):
            continue
        print(f"{key}: {r[key]}")
    print("\n--- текст ---\n" + r["text"])
    print("\n--- сводка из журнала ---\n" + r["summary"])
    if r["attachment_bytes"]:
        print(f"\nархив: {os.path.join(REPORTS, str(report_id), 'report.zip')}")


def cmd_status(report_id: int, status: str, note: str):
    if status not in STATUSES:
        sys.exit("статус: " + ", ".join(sorted(STATUSES)))
    with db() as conn:
        n = conn.execute("UPDATE reports SET status=?, note=? WHERE id=?", (status, note, report_id)).rowcount
    print("ok" if n else f"нет отчёта #{report_id}")


def main(argv: list[str]):
    os.makedirs(REPORTS, mode=0o700, exist_ok=True)
    command = argv[1] if len(argv) > 1 else "serve"
    if command == "serve":
        global SALT
        SALT = salt()
        db().close()
        print(f"dictor-feedback on :{PORT}, data in {DATA}", flush=True)
        ThreadingHTTPServer(("0.0.0.0", PORT), Handler).serve_forever()
    elif command == "list":
        cmd_list("--all" in argv)
    elif command == "show":
        cmd_show(int(argv[2]))
    elif command == "status":
        cmd_status(int(argv[2]), argv[3], " ".join(argv[4:]))
    elif command == "path":
        print(os.path.join(REPORTS, str(int(argv[2])), "report.zip"))
    else:
        sys.exit(__doc__)


SALT = b""

if __name__ == "__main__":
    main(sys.argv)
