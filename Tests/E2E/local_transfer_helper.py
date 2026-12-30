#!/usr/bin/env python3
"""Test-only local tracker + seeder setup for FetchFlow local transfer E2E.

Creates a deterministic payload, a single-file torrent pointing at a local HTTP
tracker, starts the compiled libtorrent seeder on 127.0.0.1, and writes
context.json for the XCUITest runner. No external network is used.
"""

from __future__ import annotations

import hashlib
import json
import os
import signal
import socket
import struct
import subprocess
import sys
import threading
import time
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

PAYLOAD_NAME = "FetchFlowE2E-payload.bin"
PAYLOAD_SIZE = 4 * 1024 * 1024
PIECE_LENGTH = 32 * 1024
SEEDER_UPLOAD_RATE = 128 * 1024


def bencode(value: object) -> bytes:
    if isinstance(value, bool):
        raise TypeError("bool is not bencoded in this helper")
    if isinstance(value, int):
        return b"i" + str(value).encode("ascii") + b"e"
    if isinstance(value, bytes):
        return str(len(value)).encode("ascii") + b":" + value
    if isinstance(value, str):
        return bencode(value.encode("utf-8"))
    if isinstance(value, list):
        return b"l" + b"".join(bencode(item) for item in value) + b"e"
    if isinstance(value, dict):
        encoded = [b"d"]
        for key in sorted(value):
            encoded.append(bencode(key))
            encoded.append(bencode(value[key]))
        encoded.append(b"e")
        return b"".join(encoded)
    raise TypeError(f"Unsupported bencode type: {type(value)!r}")


def free_loopback_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.bind(("127.0.0.1", 0))
        return int(sock.getsockname()[1])


def build_torrent(payload: bytes, announce_url: str) -> tuple[bytes, str]:
    pieces = b"".join(
        hashlib.sha1(payload[offset : offset + PIECE_LENGTH]).digest()
        for offset in range(0, len(payload), PIECE_LENGTH)
    )
    info = {
        b"length": len(payload),
        b"name": PAYLOAD_NAME.encode("utf-8"),
        b"piece length": PIECE_LENGTH,
        b"pieces": pieces,
    }
    torrent = {b"announce": announce_url.encode("utf-8"), b"info": info}
    info_hash = hashlib.sha1(bencode(info)).hexdigest()
    return bencode(torrent), info_hash


def make_tracker(seeder_port: int) -> ThreadingHTTPServer:
    class TrackerHandler(BaseHTTPRequestHandler):
        def do_GET(self) -> None:  # noqa: N802
            if urllib.parse.urlparse(self.path).path != "/announce":
                self.send_response(404)
                self.end_headers()
                return
            peers = socket.inet_aton("127.0.0.1") + struct.pack("!H", seeder_port)
            body = bencode({b"interval": 1, b"peers": peers})
            self.send_response(200)
            self.send_header("Content-Type", "text/plain")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, format: str, *args: object) -> None:  # noqa: A002
            print(f"TRACKER {time.monotonic():.3f} {format % args}", flush=True)

    return ThreadingHTTPServer(("127.0.0.1", 0), TrackerHandler)


def main(argv: list[str]) -> int:
    if len(argv) != 5:
        print(f"Usage: {argv[0]} <work-dir> <seeder-binary> <download-dir> <support-dir>", file=sys.stderr)
        return 2

    work_dir = Path(argv[1]).resolve()
    seeder_binary = Path(argv[2]).resolve()
    download_dir = Path(argv[3]).resolve()
    support_dir = Path(argv[4]).resolve()
    for label, directory in (("download", download_dir), ("support", support_dir)):
        if not directory.is_dir():
            print(f"ERROR: {label} directory does not exist: {directory}", file=sys.stderr)
            return 2
    if not seeder_binary.is_file() or not os.access(seeder_binary, os.X_OK):
        print(f"ERROR: seeder binary not executable: {seeder_binary}", file=sys.stderr)
        return 2

    seed_dir = work_dir / "seed"
    seed_dir.mkdir(parents=True, exist_ok=True)
    payload = bytes((index * 31 + 7) % 256 for index in range(PAYLOAD_SIZE))
    (seed_dir / PAYLOAD_NAME).write_bytes(payload)
    payload_sha256 = hashlib.sha256(payload).hexdigest()

    seeder_port = free_loopback_port()
    tracker = make_tracker(seeder_port)
    tracker_thread = threading.Thread(target=tracker.serve_forever, daemon=True)
    tracker_thread.start()
    tracker_port = int(tracker.server_address[1])

    announce_url = f"http://127.0.0.1:{tracker_port}/announce"
    torrent_bytes, info_hash = build_torrent(payload, announce_url)
    torrent_path = work_dir / "FetchFlowE2E.torrent"
    torrent_path.write_bytes(torrent_bytes)

    ready_path = work_dir / "seeder.ready"
    seeder_log = (work_dir / "seeder.log").open("wb")
    seeder = subprocess.Popen(
        [
            str(seeder_binary),
            str(torrent_path),
            str(seed_dir),
            str(seeder_port),
            str(ready_path),
            str(SEEDER_UPLOAD_RATE),
        ],
        stdout=seeder_log,
        stderr=subprocess.STDOUT,
    )

    stopping = False

    def stop(_signum: int, _frame: object) -> None:
        nonlocal stopping
        stopping = True

    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGINT, stop)

    try:
        deadline = time.monotonic() + 20.0
        while time.monotonic() < deadline:
            if ready_path.is_file():
                break
            if seeder.poll() is not None:
                print(f"ERROR: seeder exited early with rc={seeder.returncode}", file=sys.stderr)
                return 1
            time.sleep(0.1)
        if not ready_path.is_file():
            print("ERROR: seeder did not become ready", file=sys.stderr)
            return 1

        magnet = (
            f"magnet:?xt=urn:btih:{info_hash}&dn={urllib.parse.quote('FetchFlowE2E')}"
            f"&tr={urllib.parse.quote(announce_url, safe='')}"
        )
        context = {
            "info_hash": info_hash,
            "magnet": magnet,
            "payload_name": PAYLOAD_NAME,
            "payload_sha256": payload_sha256,
            "payload_size": PAYLOAD_SIZE,
            "seeder_port": seeder_port,
            "tracker_port": tracker_port,
            "announce_url": announce_url,
            "download_directory": str(download_dir),
            "support_directory": str(support_dir),
        }
        tmp_context = work_dir / "context.json.tmp"
        tmp_context.write_text(json.dumps(context, indent=2) + "\n", encoding="utf-8")
        tmp_context.replace(work_dir / "context.json")
        print(f"READY info_hash={info_hash} tracker_port={tracker_port} seeder_port={seeder_port}", flush=True)

        while not stopping and seeder.poll() is None:
            time.sleep(0.2)
        return 0
    finally:
        if seeder.poll() is None:
            seeder.terminate()
            try:
                seeder.wait(timeout=5)
            except subprocess.TimeoutExpired:
                seeder.kill()
                seeder.wait(timeout=5)
        seeder_log.close()
        tracker.shutdown()
        tracker.server_close()


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
