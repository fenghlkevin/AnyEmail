"""One read-only watcher per configured account. The pipe never carries message content."""
import imaplib
import json
import re
import ssl
import sys
import time
from pathlib import Path


def checkpoint(conn):
    status, data = conn.status("INBOX", "(UIDVALIDITY UIDNEXT)")
    if status != "OK":
        raise OSError("STATUS unavailable")
    fields = dict(re.findall(rb"(UIDVALIDITY|UIDNEXT) (\d+)", data[0].upper()))
    return [int(fields[b"UIDVALIDITY"]), int(fields[b"UIDNEXT"])]


def watch(account):
    delay = 3
    last = None
    while True:
        try:
            with imaplib.IMAP4_SSL(account["host"], account.get("port", 993),
                                   ssl_context=ssl.create_default_context(), timeout=30) as conn:
                conn.login(account["email"], Path(account["passwordFile"]).read_text().strip())
                if account["host"].lower() in {"imap.163.com", "imap.126.com"} and "ID" in conn.capabilities:
                    conn.xatom("ID", '("name" "AnyEmail" "version" "0.2")')
                if conn.select("INBOX", readonly=True)[0] != "OK":
                    raise OSError("INBOX unavailable")
                delay = 3
                while True:
                    current = checkpoint(conn)
                    if current != last:
                        print(json.dumps(current), flush=True)
                        last = current
                    if "IDLE" in conn.capabilities:
                        with conn.idle(duration=1200) as idle:
                            for kind, _ in idle:
                                if kind in ("EXISTS", "RECENT", "BYE"):
                                    break
                    else:
                        time.sleep(90)
        except (OSError, imaplib.IMAP4.error, ValueError, KeyError):
            print("IMAP unavailable; reconnecting", file=sys.stderr)
            time.sleep(delay)
            delay = min(120, delay * 2)


if __name__ == "__main__":
    if not hasattr(imaplib.IMAP4, "idle"):
        sys.exit("Python 3.14+ required")
    watch(json.load(sys.stdin))
