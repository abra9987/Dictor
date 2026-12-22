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

Пределы (все — константы ниже):
  - частота: 5 отчётов за 10 минут и 30 за сутки с одного адреса, 300 за
    сутки всего (суточный счёт идёт по базе и переживает перезапуск);
  - диск: архивы вместе не больше MAX_TOTAL_ATTACHMENTS, дальше — 507;
  - соединения: не больше MAX_CONNECTIONS сразу, тело читается с пределом
    простоя READ_IDLE_SECONDS между кусками — медленная, но живая отправка
    доходит, молчащее соединение закрывается.
"""

import base64
import datetime as dt
import hashlib
import itertools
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
# Скобок и запятых в теле: из каждых двух байт `{}` получается объект Python, и
# 12 МБ такого «отчёта» съедают больше памяти, чем отпущено контейнеру. В base64
# этих знаков нет, а полезного текста не больше 14 тысяч — честный отчёт далеко.
MAX_JSON_MARKS = 100_000
# Вложенные скобки json разбирает рекурсией на C. У потока в alpine стек мал, и
# десяти тысяч `[` подряд хватало, чтобы уронить весь процесс, а не один запрос.
PARSE_STACK_BYTES = 16 * 1024 * 1024
KINDS = {"problem", "idea"}
STATUSES = {"new", "seen", "fixed", "wontfix", "idea-later"}
PER_IP_WINDOW = 600                  # 10 минут
PER_IP_MAX = 5
PER_IP_DAY_MAX = 30
GLOBAL_DAY_MAX = 300
MAX_TOTAL_ATTACHMENTS = int(os.environ.get("FEEDBACK_MAX_TOTAL", str(1024 * 1024 * 1024)))
MAX_CONNECTIONS = 24                 # контейнеру разрешено 64 потока
# Одновременно принимаемых тел. Чтение стоит до ~27 МБ на тело, а разбор — до
# ~125 МБ: один эмодзи в 12 МБ текста, и Python держит каждую букву в четырёх
# байтах. Два таких разбора сразу заняли 279 МБ при 256 МБ у контейнера, по
# одному (_parse_lock) — 182 МБ. Мерено на Mac, Python 3.12.
MAX_BODIES = 2
READ_IDLE_SECONDS = float(os.environ.get("FEEDBACK_READ_IDLE", "20"))
READ_CHUNK = 64 * 1024
# Срок на всё тело считается от объявленного размера: минута плюс время
# передачи на самой медленной скорости, которую ещё считаем живой.
READ_GRACE_SECONDS = float(os.environ.get("FEEDBACK_READ_GRACE", "60"))
READ_MIN_BYTES_PER_SECOND = 4 * 1024

_lock = threading.Lock()
_store_lock = threading.Lock()
_parse_lock = threading.Lock()
_hits: dict[str, list[float]] = {}
_connections = threading.BoundedSemaphore(MAX_CONNECTIONS)
_bodies = threading.BoundedSemaphore(MAX_BODIES)
_in_flight: set[str] = set()         # адреса, чьё тело читается прямо сейчас


class StorageFull(Exception):
    pass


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


def client_ip(forwarded_for: str, peer: str) -> str:
    """Адрес, по которому считается частота.

    Прокси перед нами один (Traefik), и он дописывает адрес того, кто к нему
    подключился, в КОНЕЦ X-Forwarded-For. Всё, что левее, прислал сам клиент
    и может быть выдумано — раньше бралось именно оно, и ограничение частоты
    обходилось одним заголовком.
    """
    last = forwarded_for.split(",")[-1].strip()
    return last or peer


def rate_limited(ip_hash: str, now: float, stored_today: int = 0) -> bool:
    """True — отказать. `stored_today` — сколько отчётов за сутки уже в базе."""
    with _lock:
        day_ago = now - 86400
        # Выметаем адреса, от которых за сутки ничего не осталось: иначе
        # словарь растёт на запись с каждого нового адреса и не убывает.
        for key in [k for k, v in _hits.items() if not v or v[-1] <= day_ago]:
            del _hits[key]
        hits = [t for t in _hits.get(ip_hash, []) if t > day_ago]
        recent = [t for t in hits if t > now - PER_IP_WINDOW]
        total = sum(len(v) for v in _hits.values())
        if (len(recent) >= PER_IP_MAX or len(hits) >= PER_IP_DAY_MAX
                or max(total, stored_today) >= GLOBAL_DAY_MAX):
            if hits:
                _hits[ip_hash] = hits
            return True
        hits.append(now)
        _hits[ip_hash] = hits
        return False


def stored_since(seconds: int) -> int:
    since = (dt.datetime.now(dt.timezone.utc) - dt.timedelta(seconds=seconds)).strftime("%Y-%m-%dT%H:%M:%SZ")
    with db() as conn:
        return conn.execute("SELECT COUNT(*) FROM reports WHERE created_at > ?", (since,)).fetchone()[0]


def body_deadline_seconds(length: int) -> float:
    return READ_GRACE_SECONDS + length / READ_MIN_BYTES_PER_SECOND


def read_body(stream, connection, length: int, idle_seconds: float) -> bytes:
    """Тело запроса кусками. Главный предел — на тишину между кусками:
    медленный канал не равен мёртвому. Общий срок есть, но он растёт с
    размером и отсекает только того, кто шлёт по байту, чтобы занять место."""
    connection.settimeout(idle_seconds)
    deadline = time.monotonic() + body_deadline_seconds(length)
    chunks = []
    left = length
    while left > 0:
        if time.monotonic() > deadline:
            raise TimeoutError("body slower than the minimum rate")
        chunk = stream.read1(min(READ_CHUNK, left))
        if not chunk:
            raise ConnectionError("body ended early")
        chunks.append(chunk)
        left -= len(chunk)
    return b"".join(chunks)


def clean(value, limit: int) -> str:
    if not isinstance(value, str):
        return ""
    # Управляющие символы, кроме перевода строки и табуляции, — вон. Дальше
    # предела не читаем: собрать сначала всю строку на 12 МБ стоило сотен МБ.
    kept = (ch for ch in value if ch in "\n\t" or ch >= " ")
    return "".join(itertools.islice(kept, limit))


def too_dense(body: bytes) -> bool:
    return sum(body.count(mark) for mark in (b"{", b"[", b",")) > MAX_JSON_MARKS


def store(payload: dict, ip_hash: str) -> int:
    kind = payload.get("kind")
    if not isinstance(kind, str) or kind not in KINDS:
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
    # Проверка места и запись — под одним замком: иначе несколько больших
    # отчётов сразу прошли бы проверку вместе.
    with _store_lock:
        with db() as conn:
            used = conn.execute("SELECT COALESCE(SUM(attachment_bytes), 0) FROM reports").fetchone()[0]
            if attachment and used + len(attachment) > MAX_TOTAL_ATTACHMENTS:
                # Без архива отчёт всё равно ценен: текст и сводка весят мало.
                raise StorageFull()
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


def accept(body: bytes, ip_hash: str) -> tuple[int, str]:
    """Разбор и запись. Разобранный отчёт живёт только здесь, под замком:
    следующий начинают разбирать, когда память этого уже свободна."""
    with _parse_lock:
        return _accept(body, ip_hash)


def _accept(body: bytes, ip_hash: str) -> tuple[int, str]:
    if too_dense(body):
        raise ValueError("structure")
    payload = json.loads(body)
    if not isinstance(payload, dict):
        raise ValueError("payload")
    return store(payload, ip_hash), payload["kind"]


class Handler(BaseHTTPRequestHandler):
    server_version = "dictor-feedback"
    sys_version = ""
    # Предел простоя сокета: заголовки, которые не приходят, и тело, которое
    # замолчало, закрывают соединение, а не держат поток.
    timeout = READ_IDLE_SECONDS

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
        ip = client_ip(self.headers.get("X-Forwarded-For", ""), self.client_address[0])
        ip_hash = hashlib.sha256(SALT + ip.encode()).hexdigest()[:16]
        if rate_limited(ip_hash, time.time(), stored_since(86400)):
            return self.reply(429, {"error": "too many reports, try later"})
        # Одно тело с адреса за раз: иначе один адрес занял бы все места
        # медленными отправками и остальные получали бы 503.
        with _lock:
            busy = ip_hash in _in_flight
            _in_flight.add(ip_hash)
        if busy:
            return self.reply(429, {"error": "one report at a time"})
        if not _bodies.acquire(blocking=False):
            with _lock:
                _in_flight.discard(ip_hash)
            return self.reply(503, {"error": "busy, try again in a minute"})
        try:
            try:
                body = read_body(self.rfile, self.connection, length, READ_IDLE_SECONDS)
            except (OSError, ConnectionError):
                # Замолчало или оборвалось: отвечать некому, поток освобождаем.
                self.close_connection = True
                sys.stderr.write("body read gave up after %d of the announced bytes\n" % length)
                return
            try:
                report_id, kind = accept(body, ip_hash)
            except StorageFull:
                sys.stderr.write("storage full: report with an archive refused\n")
                return self.reply(507, {"error": "storage full, send without the archive"})
            except RecursionError:
                return self.reply(400, {"error": "bad report", "field": "nesting"})
            except (ValueError, json.JSONDecodeError, base64.binascii.Error) as exc:
                return self.reply(400, {"error": "bad report", "field": str(exc)[:40]})
        finally:
            _bodies.release()
            with _lock:
                _in_flight.discard(ip_hash)
        sys.stderr.write("report %d stored (%s)\n" % (report_id, kind))
        self.reply(200, {"id": report_id})


class Server(ThreadingHTTPServer):
    """Не больше MAX_CONNECTIONS потоков: контейнеру отпущено 64, и без
    предела десятки молчащих соединений заняли бы их все."""
    daemon_threads = True
    request_queue_size = 32

    def __init__(self, *args, **kwargs):
        threading.stack_size(PARSE_STACK_BYTES)
        super().__init__(*args, **kwargs)

    def process_request(self, request, client_address):
        if not _connections.acquire(blocking=False):
            try:
                request.sendall(b"HTTP/1.0 503 Service Unavailable\r\nContent-Length: 0\r\n\r\n")
            except OSError:
                pass
            self.shutdown_request(request)
            return
        super().process_request(request, client_address)

    def process_request_thread(self, request, client_address):
        try:
            super().process_request_thread(request, client_address)
        finally:
            _connections.release()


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
        Server(("0.0.0.0", PORT), Handler).serve_forever()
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
