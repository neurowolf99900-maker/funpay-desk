"""Loopback HTTP bridge for the private FunPay Desk HTTPS endpoint."""

import configparser
import hmac
import json
import logging
import math
import os
import re
import sys
import threading
import time
from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlsplit


LOG = logging.getLogger("funpay-desk")
MSK = timezone(timedelta(hours=3))
CURRENCIES = {"₽": "RUB", "$": "USD", "€": "EUR", "RUB": "RUB", "USD": "USD", "EUR": "EUR"}
SAFE_CATEGORY = re.compile(r"[\w .,()/+–-]{1,75}", re.UNICODE)
BRANDS = {
    "TELEGRAM": "Telegram", "TIKTOK": "TikTok", "VK": "VK", "KICK": "Kick",
    "TWITCH": "Twitch", "YOUTUBE": "YouTube", "TWITTER / X": "X",
    "INSTAGRAM": "Instagram", "DISCORD": "Discord", "STEAM": "Steam",
}
KINDS = (
    ("ПРОСМОТР", "просмотры"), ("ГОЛОС", "голоса"), ("ПОДПИСЧ", "подписчики"),
    ("ЛАЙК", "лайки"), ("РЕАКЦ", "реакции"), ("ЧАТ-БОТ", "чат-боты"),
    ("ЗАПУСК БОТА", "запуск бота"), ("ЗРИТЕЛ", "зрители"),
    ("РЕПОСТ", "репосты"), ("КОММЕНТ", "комментарии"),
)


def title_for(order):
    description = str(order.description or "")
    if "аренда steam" in description.casefold():
        return "Steam · аренда"
    parts = re.findall(r"〖([^〗]{1,150})〗", description)[:2]
    if len(parts) == 2:
        brand = BRANDS.get(parts[0].strip().upper())
        if brand:
            offer = parts[1].upper()
            kind = next((name for pattern, name in KINDS if pattern in offer), "услуги")
            return f"{brand} · {kind}"
    category = str(getattr(order, "subcategory_name", "") or "")
    if SAFE_CATEGORY.fullmatch(category):
        return category
    return "Другая категория"


def order_row(order, first_day, last_day):
    key = str(order.id)
    if not re.fullmatch(r"[A-Z0-9]{8}", key):
        return None
    day = str(order.date)[:10]
    if not first_day <= day <= last_day:
        return None
    currency = CURRENCIES.get(str(order.currency))
    if currency is None:
        return None
    return {
        "id": key, "day": day, "title": title_for(order), "status": order.status.name,
        "price": round(float(order.price), 2), "currency": currency,
    }


def snapshot(account_factory):
    account = account_factory()
    account.get()
    now = datetime.now(MSK)
    first = (now.date() - timedelta(days=89)).isoformat()
    last = now.date().isoformat()
    cursor = None
    complete = False
    orders = {}
    for _ in range(25):
        next_cursor, sales, *_ = account.get_sales(start_from=cursor)
        if not sales:
            complete = True
            break
        older = False
        for order in sales:
            older |= str(order.date)[:10] < first
            row = order_row(order, first, last)
            if row is not None:
                orders[row["id"]] = row
        if older or not next_cursor:
            complete = True
            break
        if next_cursor == cursor:
            break
        cursor = next_cursor
    balance = account.total_balance
    if not isinstance(balance, (float, int)) or not math.isfinite(balance):
        balance = None
    return {
        "balance": balance, "updated_at": now.astimezone(timezone.utc).isoformat(timespec="seconds").replace("+00:00", "Z"),
        "as_of": last, "complete": complete,
        "orders": sorted(orders.values(), key=lambda row: row["day"], reverse=True),
    }


class API(BaseHTTPRequestHandler):
    token = b""
    account_factory = None
    lock = threading.Lock()
    payload = None
    expires = 0.0
    failed_until = 0.0

    def log_message(self, *_):
        pass

    def reply(self, status, data):
        body = json.dumps(data, ensure_ascii=False, allow_nan=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        try:
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def do_GET(self):
        if urlsplit(self.path).path != "/v1/dashboard":
            self.reply(404, {"error": "not_found"})
            return
        values = self.headers.get_all("Authorization", [])
        supplied = values[0].encode("latin-1") if len(values) == 1 else b""
        cls = type(self)
        if not cls.token or not hmac.compare_digest(supplied, b"Bearer " + cls.token):
            self.reply(401, {"error": "unauthorized"})
            return
        with cls.lock:
            if time.monotonic() >= max(cls.expires, cls.failed_until):
                try:
                    cls.payload = snapshot(cls.account_factory)
                    cls.expires = time.monotonic() + 180
                except Exception as error:
                    cls.failed_until = time.monotonic() + 45
                    LOG.warning("FunPay refresh failed (%s)", type(error).__name__)
            payload = cls.payload
        if payload is None:
            self.reply(502, {"error": "upstream_unavailable"})
        else:
            self.reply(200, payload)


def main():
    root = Path(os.environ["FUNPAY_CARDINAL_DIR"]).resolve(strict=True)
    token_file = Path(os.environ["FUNPAY_DESK_TOKEN_FILE"])
    if token_file.stat().st_mode & 0o077:
        raise RuntimeError("The token file needs mode 0600")
    API.token = token_file.read_bytes().strip()
    if not re.fullmatch(rb"[A-Za-z0-9_-]{43,128}", API.token):
        raise RuntimeError("Invalid dashboard token")
    sys.path.insert(0, str(root))
    from FunPayAPI.account import Account

    config = configparser.ConfigParser(interpolation=None)
    config.read(root / "configs/_main.cfg", encoding="utf-8")
    key = config["FunPay"]["golden_key"]
    API.account_factory = staticmethod(lambda: Account(key))
    server = ThreadingHTTPServer(("127.0.0.1", int(os.environ.get("FUNPAY_DESK_PORT", "8751"))), API)
    server.serve_forever()


if __name__ == "__main__":
    main()
