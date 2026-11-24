"""Optional target notifications. Credentials never enter API responses or logs."""
import json
import logging
import os
import threading
from urllib.request import Request, urlopen
from backend.app.runtime_paths import app_root


def send_target_alert(message):
    def deliver():
        try:
            values = {}
            path = app_root() / ".env"
            if path.exists():
                for line in path.read_text(encoding="utf-8-sig").splitlines():
                    key, sep, value = line.partition("=")
                    if sep and not key.strip().startswith("#"):
                        values[key.strip()] = value.strip().strip("\"'")
            token = os.environ.get("TELEGRAM_BOT_TOKEN", values.get("TELEGRAM_BOT_TOKEN", ""))
            chat = os.environ.get("TELEGRAM_CHAT_ID", values.get("TELEGRAM_CHAT_ID", ""))
            if not token or not chat:
                logging.warning("Telegram target alert skipped: credentials missing")
                return
            request = Request("https://api.telegram.org/bot" + token + "/sendMessage",
                data=json.dumps({"chat_id": chat, "text": message}).encode("utf-8"),
                headers={"Content-Type": "application/json"}, method="POST")
            with urlopen(request, timeout=10) as response:
                if not json.load(response).get("ok"):
                    logging.warning("Telegram target alert was rejected")
        except Exception:
            # Exceptions can contain the token-bearing URL: do not log them.
            logging.warning("Telegram target alert could not be delivered")
    worker = threading.Thread(target=deliver, daemon=True)
    worker.start()
    return worker
