"""Test receiver for the watch app: moves the pointer and reports the delay.

    python watch/receiver.py [--speed 30] [--flip-x] [--flip-y] [--dry-run]

It accepts anyone on your network while it runs, so close it when you're done.
"""

from __future__ import annotations

import argparse
import json
import math
import socket
import sys
import time
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "windows"))


def pixels(body: bytes, speed: float, flip_x: bool, flip_y: bool) -> tuple[float, float, bool, float]:
    """(dx, dy, click, round trip ms) from one request; raises ValueError if it isn't one."""
    data = json.loads(body)
    try:
        values = [float(data[k]) for k in ("dx", "dy", "rtt")]
        click = data["click"] is True
    except (KeyError, TypeError) as exc:
        raise ValueError("not a watch message") from exc
    if not all(math.isfinite(v) for v in values):
        raise ValueError("not a number")
    dx, dy, rtt = values
    dx, dy = (max(-90.0, min(90.0, v)) for v in (dx, dy))  # degrees
    return dx * speed * (-1 if flip_x else 1), dy * speed * (-1 if flip_y else 1), click, rtt


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=5006)
    parser.add_argument("--speed", type=float, default=30, help="pixels per degree")
    parser.add_argument("--flip-x", action="store_true")
    parser.add_argument("--flip-y", action="store_true")
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()
    mouse = None
    if not args.dry_run:
        from mouse_win import WindowsMouse
        mouse = WindowsMouse()
    rest = [0.0, 0.0]
    seen = {"count": 0, "since": time.monotonic()}

    class Handler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"  # reuse the connection: much less delay

        def do_POST(self) -> None:
            length = min(int(self.headers.get("Content-Length") or 0), 512)
            try:
                dx, dy, click, rtt = pixels(self.rfile.read(length), args.speed, args.flip_x, args.flip_y)
            except ValueError:
                self.send_error(400)
                return
            self.send_response(204)
            self.send_header("Content-Length", "0")
            self.end_headers()
            rest[0] += dx
            rest[1] += dy
            step = int(rest[0]), int(rest[1])
            rest[0] -= step[0]
            rest[1] -= step[1]
            if mouse is not None:
                x, y = mouse.position()
                left, top, right, bottom = mouse.bounds()
                mouse.move(max(left, min(right, x + step[0])), max(top, min(bottom, y + step[1])))
                if click:
                    mouse.click("left")
            seen["count"] += 1
            now = time.monotonic()
            if now - seen["since"] >= 2 or click:
                print(f"{seen['count']} messages, last round trip {rtt:.0f} ms{', click' if click else ''}")
                seen["count"], seen["since"] = 0, now

        def log_message(self, *_args) -> None:
            pass

    addresses = socket.gethostbyname_ex(socket.gethostname())[2]
    print(f"Type one of these into the watch: {', '.join(addresses)}  (port {args.port})")
    HTTPServer(("0.0.0.0", args.port), Handler).serve_forever()


if __name__ == "__main__":
    main()
