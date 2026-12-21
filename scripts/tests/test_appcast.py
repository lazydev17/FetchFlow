#!/usr/bin/env python3
"""Structural and policy tests for generated Sparkle appcast validation."""

from __future__ import annotations

import base64
import importlib.util
import plistlib
import sys
import tempfile
import unittest
import xml.etree.ElementTree as ET
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
VERIFY_APPCAST = REPO_ROOT / "scripts" / "verify_appcast.py"
SPARKLE_NS = "http://www.andymatuschak.org/xml-namespaces/sparkle"
TEST_PUBLIC_KEY = base64.b64encode(bytes(range(32))).decode()
TEST_SIGNATURE = base64.b64encode(bytes(range(64))).decode()
REPO = "lazydev17/FetchFlow"
ZIP_BYTES = b"PK-test-zip-payload" * 16


def load_verifier_module():
    if not VERIFY_APPCAST.is_file():
        raise AssertionError(f"Missing appcast validator: {VERIFY_APPCAST}")
    spec = importlib.util.spec_from_file_location("verify_appcast", VERIFY_APPCAST)
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


def item_xml(
    version: str,
    build: int,
    *,
    url: str | None = None,
    length: int = len(ZIP_BYTES),
    signature: str | None = TEST_SIGNATURE,
) -> str:
    if url is None:
        url = f"https://github.com/{REPO}/releases/download/v{version}/FetchFlow-{version}.zip"
    signature_attr = f' sparkle:edSignature="{signature}"' if signature is not None else ""
    return (
        "<item>"
        f"<title>{version}</title>"
        f"<sparkle:version>{build}</sparkle:version>"
        f"<sparkle:shortVersionString>{version}</sparkle:shortVersionString>"
        f'<enclosure url="{url}" length="{length}" type="application/octet-stream"{signature_attr}/>'
        "</item>"
    )


def feed_xml(items: list[str]) -> str:
    return (
        '<?xml version="1.0" standalone="yes"?>'
        f'<rss xmlns:sparkle="{SPARKLE_NS}" version="2.0">'
        "<channel><title>FetchFlow</title>"
        + "".join(items)
        + "</channel></rss>"
    )


EMPTY_FEED = feed_xml([])
OLD_ITEM = item_xml("1.0.0", 10000)
TARGET_ITEM = item_xml("1.0.1", 10001)


class AppcastValidatorTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.module = load_verifier_module()

    def setUp(self) -> None:
        self.temp = tempfile.TemporaryDirectory()
        self.temp_dir = Path(self.temp.name)
        self.addCleanup(self.temp.cleanup)
        self.zip_path = self.temp_dir / "FetchFlow-1.0.1.zip"
        self.zip_path.write_bytes(ZIP_BYTES)
        self.plist_path = self.temp_dir / "Info.plist"
        with self.plist_path.open("wb") as plist_file:
            plistlib.dump({"SUPublicEDKey": TEST_PUBLIC_KEY}, plist_file)
        self.verifier_calls: list[tuple[str, Path, str]] = []

    def fake_verifier(self, public_key: str, zip_path: Path, signature: str) -> bool:
        self.verifier_calls.append((public_key, zip_path, signature))
        return True

    def validate(self, feed_items: list[str], previous_items: list[str] | None = None, **overrides):
        feed = self.module.parse_feed_text(feed_xml(feed_items))
        previous = (
            self.module.parse_feed_text(feed_xml(previous_items))
            if previous_items is not None
            else None
        )
        params = {
            "target_version": "1.0.1",
            "target_build": 10001,
            "target_tag": "v1.0.1",
            "zip_path": self.zip_path,
            "app_info_plist": self.plist_path,
            "repository": REPO,
            "signature_verifier": self.fake_verifier,
        }
        params.update(overrides)
        return self.module.validate_feed(feed, previous, **params)

    def assert_feed_rejected(self, feed_items: list[str], previous_items: list[str] | None = None, **overrides):
        with self.assertRaises(self.module.AppcastValidationError):
            self.validate(feed_items, previous_items, **overrides)

    def test_valid_first_release_passes(self) -> None:
        self.assertEqual(self.validate([TARGET_ITEM], []), 1)
        self.assertEqual(self.verifier_calls, [(TEST_PUBLIC_KEY, self.zip_path, TEST_SIGNATURE)])

    def test_valid_feed_with_preserved_history_passes(self) -> None:
        self.assertEqual(self.validate([TARGET_ITEM, OLD_ITEM], [OLD_ITEM]), 2)

    def test_previous_tag_requires_matching_nonempty_previous_feed(self) -> None:
        self.assertEqual(self.validate([TARGET_ITEM, OLD_ITEM], [OLD_ITEM], previous_tag="v1.0.0"), 2)
        self.assert_feed_rejected([TARGET_ITEM, OLD_ITEM], [OLD_ITEM], previous_tag="v9.9.9")
        self.assert_feed_rejected([TARGET_ITEM], [], previous_tag="v1.0.0")

    def test_multiple_channels_fail_parse(self) -> None:
        xml = (
            '<?xml version="1.0" standalone="yes"?>'
            f'<rss xmlns:sparkle="{SPARKLE_NS}" version="2.0">'
            f"<channel><title>FetchFlow</title>{TARGET_ITEM}</channel>"
            f"<channel><title>Shadow</title>{OLD_ITEM}</channel>"
            "</rss>"
        )
        with self.assertRaises(self.module.AppcastValidationError):
            self.module.parse_feed_text(xml)

    def test_multiple_enclosures_fail_parse(self) -> None:
        shadow_enclosure = (
            '<enclosure url="http://example.invalid/shadow.zip" length="1" '
            'type="application/octet-stream" '
            f'sparkle:edSignature="{TEST_SIGNATURE}"/>'
        )
        duplicate = TARGET_ITEM.replace("</item>", shadow_enclosure + "</item>")
        with self.assertRaises(self.module.AppcastValidationError):
            self.module.parse_feed_text(feed_xml([duplicate]))

    def test_missing_target_item_fails(self) -> None:
        self.assert_feed_rejected([OLD_ITEM], [OLD_ITEM])

    def test_wrong_target_url_fails(self) -> None:
        bad = item_xml(
            "1.0.1",
            10001,
            url=f"https://github.com/{REPO}/releases/download/v9.9.9/FetchFlow-1.0.1.zip",
        )
        self.assert_feed_rejected([bad, OLD_ITEM], [OLD_ITEM])

    def test_wrong_target_length_fails(self) -> None:
        bad = item_xml("1.0.1", 10001, length=len(ZIP_BYTES) + 1)
        self.assert_feed_rejected([bad, OLD_ITEM], [OLD_ITEM])

    def test_missing_target_signature_fails_parse(self) -> None:
        bad = item_xml("1.0.1", 10001, signature=None)
        with self.assertRaises(self.module.AppcastValidationError):
            self.module.parse_feed_text(feed_xml([bad]))

    def test_dropped_previous_item_fails(self) -> None:
        self.assert_feed_rejected([TARGET_ITEM], [OLD_ITEM])

    def test_changed_previous_item_fails(self) -> None:
        changed = item_xml("1.0.0", 10000, length=len(ZIP_BYTES) + 7)
        self.assert_feed_rejected([TARGET_ITEM, changed], [OLD_ITEM])

    def test_unexpected_extra_item_fails(self) -> None:
        extra = item_xml("0.9.0", 900)
        self.assert_feed_rejected([TARGET_ITEM, OLD_ITEM, extra], [OLD_ITEM])

    def test_lower_target_build_fails(self) -> None:
        newer = item_xml("1.0.2", 10002)
        self.assert_feed_rejected([TARGET_ITEM, newer], [newer])

    def test_duplicate_build_fails_parse(self) -> None:
        duplicate = item_xml("1.0.2", 10001)
        with self.assertRaises(self.module.AppcastValidationError):
            self.module.parse_feed_text(feed_xml([TARGET_ITEM, duplicate]))

    def test_unsigned_historical_item_fails_parse(self) -> None:
        unsigned = item_xml("1.0.0", 10000, signature=None)
        with self.assertRaises(self.module.AppcastValidationError):
            self.module.parse_feed_text(feed_xml([TARGET_ITEM, unsigned]))

    def test_target_already_in_previous_feed_fails(self) -> None:
        self.assert_feed_rejected([TARGET_ITEM, OLD_ITEM], [TARGET_ITEM, OLD_ITEM])

    def test_invalid_app_public_key_fails(self) -> None:
        with self.plist_path.open("wb") as plist_file:
            plistlib.dump({"SUPublicEDKey": base64.b64encode(b"short").decode()}, plist_file)
        self.assert_feed_rejected([TARGET_ITEM])

    def test_signature_verifier_false_fails(self) -> None:
        self.assert_feed_rejected([TARGET_ITEM], signature_verifier=lambda *_: False)

    def test_signature_verifier_exception_fails_closed(self) -> None:
        def broken_verifier(*_args):
            raise RuntimeError("verifier unavailable")

        self.assert_feed_rejected([TARGET_ITEM], signature_verifier=broken_verifier)


if __name__ == "__main__":
    unittest.main()
