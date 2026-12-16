#!/usr/bin/env python3
"""Lightweight local JSON API server (127.0.0.1:8791) backing ZEROUONE Copilot."""

from __future__ import annotations

import argparse
import json
import signal
import subprocess
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any
from urllib.parse import parse_qs, urlparse

from engine import CopilotEngine

HOST = "127.0.0.1"
DEFAULT_PORT = 8791


def make_handler(engine: CopilotEngine) -> type[BaseHTTPRequestHandler]:
    class Handler(BaseHTTPRequestHandler):
        def log_message(self, format: str, *args: Any) -> None:  # noqa: A002
            return

        def _send_json(self, code: int, payload: Any) -> None:
            body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
            self.send_response(code)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(body)

        def _read_json(self) -> dict[str, Any]:
            length = int(self.headers.get("Content-Length", "0") or 0)
            raw = self.rfile.read(min(length, 65536)) if length > 0 else b"{}"
            return json.loads(raw.decode("utf-8"))

        def do_GET(self) -> None:  # noqa: N802
            parsed = urlparse(self.path)
            qs = parse_qs(parsed.query)
            arg = lambda k, d="": qs.get(k, [d])[0]

            if parsed.path == "/api/state":
                self._send_json(200, engine.get_state())
            elif parsed.path == "/api/recommendations":
                res = engine.recommend(
                    seed_path=arg("seed") or None,
                    crate=arg("crate"),
                    genre=arg("genre"),
                    energy_dir=arg("energy", "hold"),
                    bpm_pct=float(arg("bpm_pct", "8")),
                    allow_double_time=arg("double_time", "1") == "1",
                    harmonic_only=arg("harmonic_only", "0") == "1",
                    hide_played=arg("hide_played", "1") == "1",
                    query=arg("q"),
                    pin_path=arg("pin") or None,
                    limit=min(100, max(5, int(arg("limit", "45")))),
                )
                self._send_json(200, res)
            elif parsed.path == "/api/new":
                limit = min(150, max(5, int(arg("limit", "60"))))
                self._send_json(200, {"items": engine.get_new_tracks(limit=limit)})
            elif parsed.path == "/api/history":
                with engine._lock:
                    items = list(engine.session_entries[: max(5, int(arg("limit", "50")))])
                self._send_json(200, {"session_id": engine.current_session_id, "items": items})
            elif parsed.path == "/api/search":
                self._send_json(200, {"items": engine.search_tracks(arg("q"), limit=35)})
            else:
                self._send_json(404, {"error": "not found"})

        def do_POST(self) -> None:  # noqa: N802
            parsed = urlparse(self.path)
            try:
                body = self._read_json()
            except (ValueError, UnicodeDecodeError):
                self._send_json(400, {"ok": False, "error": "invalid json"})
                return

            if parsed.path == "/api/rescan":
                engine.refresh_all(initial=False)
                self._send_json(200, {"ok": True})
            elif parsed.path == "/api/seen_new":
                engine.mark_new_seen()
                self._send_json(200, {"ok": True})
            elif parsed.path == "/api/reveal":
                target = str(body.get("path", ""))
                p = Path(target)
                if not p.is_file():
                    self._send_json(404, {"ok": False, "error": "file not found"})
                    return
                # Only allow revealing known audio files inside tracked library
                if not engine.has_track(target):
                    self._send_json(403, {"ok": False, "error": "path outside library"})
                    return
                subprocess.Popen(["open", "-R", str(p)])
                self._send_json(200, {"ok": True})
            elif parsed.path == "/api/prep_track":
                target = str(body.get("path", ""))
                if not engine.has_track(target):
                    self._send_json(403, {"ok": False, "error": "path outside library"})
                    return
                ok, msg = engine.prep_single_track(target)
                self._send_json(200 if ok else 409, {"ok": ok, "message": msg})
            else:
                self._send_json(404, {"ok": False, "error": "not found"})

    return Handler


def main() -> int:
    ap = argparse.ArgumentParser(description="ZEROUONE DJ Copilot local API server.")
    ap.add_argument("--port", type=int, default=DEFAULT_PORT)
    args = ap.parse_args()

    engine = CopilotEngine()
    server = ThreadingHTTPServer((HOST, args.port), make_handler(engine))
    server.daemon_threads = True

    def _shutdown(_sig: int, _frame: Any) -> None:
        engine.stop()
        sys.exit(0)

    signal.signal(signal.SIGTERM, _shutdown)
    signal.signal(signal.SIGINT, _shutdown)
    print(f"ZEROUONE Copilot API listening on http://{HOST}:{args.port}", flush=True)
    try:
        server.serve_forever()
    finally:
        engine.stop()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
