#!/usr/bin/env python3
"""macOS integration test for real Ed25519 appcast signature verification."""

from __future__ import annotations

import base64
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
SPARKLE_NS = "http://www.andymatuschak.org/xml-namespaces/sparkle"
VERIFY_APPCAST = REPO_ROOT / "scripts" / "verify_appcast.py"
SIGNATURE_HELPER = REPO_ROOT / "scripts" / "verify_sparkle_signature.swift"
SIGN_UPDATE = REPO_ROOT / "scripts" / "bin" / "sign_update"
REPO = "lazydev17/FetchFlow"
TEST_SEED = base64.b64encode(bytes(range(32))).decode()


def empty_feed() -> str:
    return (
        '<?xml version="1.0" standalone="yes"?>'
        f'<rss xmlns:sparkle="{SPARKLE_NS}" version="2.0">'
        "<channel><title>FetchFlow</title></channel></rss>"
    )


def feed_with_item(version: str, build: int, zip_path: Path, signature: str) -> str:
    url = f"https://github.com/{REPO}/releases/download/v{version}/FetchFlow-{version}.zip"
    return (
        '<?xml version="1.0" standalone="yes"?>'
        f'<rss xmlns:sparkle="{SPARKLE_NS}" version="2.0">'
        "<channel><title>FetchFlow</title><item>"
        f"<title>{version}</title>"
        f"<sparkle:version>{build}</sparkle:version>"
        f"<sparkle:shortVersionString>{version}</sparkle:shortVersionString>"
        f'<enclosure url="{url}" length="{zip_path.stat().st_size}" '
        f'type="application/octet-stream" sparkle:edSignature="{signature}"/>'
        "</item></channel></rss>"
    )


class AppcastSignatureIntegrationTests(unittest.TestCase):
    @unittest.skipUnless(sys.platform == "darwin" and shutil.which("swift"), "requires macOS Swift toolchain")
    def test_swift_verifier_accepts_valid_signature_and_rejects_tampering(self) -> None:
        with tempfile.TemporaryDirectory() as temp_name:
            temp_dir = Path(temp_name)
            key_file = temp_dir / "throwaway.key"
            key_file.write_text(TEST_SEED, encoding="utf-8")

            derived = subprocess.run(
                ["swift", str(SIGNATURE_HELPER), "derive"],
                input=TEST_SEED,
                check=True,
                capture_output=True,
                text=True,
            )
            public_key = derived.stdout.strip()

            zip_path = temp_dir / "FetchFlow-1.0.0.zip"
            zip_path.write_bytes(b"PK-rehearsal-archive-bytes" * 32)
            signed = subprocess.run(
                [str(SIGN_UPDATE), "--ed-key-file", str(key_file), "-p", str(zip_path)],
                check=True,
                capture_output=True,
                text=True,
            )
            signature = signed.stdout.strip()
            self.assertTrue(signature)
            base64.b64decode(signature, validate=True)

            info_plist = temp_dir / "Info.plist"
            with info_plist.open("wb") as plist_file:
                plistlib.dump({"SUPublicEDKey": public_key}, plist_file)

            previous_feed = temp_dir / "previous.xml"
            previous_feed.write_text(empty_feed(), encoding="utf-8")
            generated_feed = temp_dir / "appcast.xml"
            generated_feed.write_text(feed_with_item("1.0.0", 10000, zip_path, signature), encoding="utf-8")

            command = [
                sys.executable,
                str(VERIFY_APPCAST),
                "--feed",
                str(generated_feed),
                "--previous-feed",
                str(previous_feed),
                "--target-version",
                "1.0.0",
                "--target-build",
                "10000",
                "--target-tag",
                "v1.0.0",
                "--zip",
                str(zip_path),
                "--app-info-plist",
                str(info_plist),
                "--repository",
                REPO,
            ]
            valid = subprocess.run(command, check=False, capture_output=True, text=True)
            self.assertEqual(valid.returncode, 0, valid.stderr)
            self.assertIn("signature=verified", valid.stdout)

            zip_path.write_bytes(zip_path.read_bytes() + b"tampered")
            generated_feed.write_text(feed_with_item("1.0.0", 10000, zip_path, signature), encoding="utf-8")
            tampered = subprocess.run(command, check=False, capture_output=True, text=True)
            self.assertNotEqual(tampered.returncode, 0)
            self.assertIn("signature", tampered.stderr.lower())


if __name__ == "__main__":
    unittest.main()
