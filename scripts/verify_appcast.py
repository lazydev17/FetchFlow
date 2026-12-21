#!/usr/bin/env python3
"""Fail-closed validator for generated FetchFlow Sparkle appcast feeds."""

from __future__ import annotations

import argparse
import base64
import binascii
import plistlib
import re
import subprocess
import sys
import urllib.parse
import xml.etree.ElementTree as ET
from dataclasses import dataclass
from pathlib import Path
from typing import Callable

SPARKLE_NS = "http://www.andymatuschak.org/xml-namespaces/sparkle"
VERSION_RE = re.compile(r"^[0-9]+(\.[0-9]+)*$")


class AppcastValidationError(ValueError):
    """Raised when a generated appcast violates release policy."""


@dataclass(frozen=True)
class FeedItem:
    short_version: str
    build: int
    url: str
    length: int
    signature: str

    @property
    def identity(self) -> tuple[str, int]:
        return (self.short_version, self.build)


SignatureVerifier = Callable[[str, Path, str], bool]


def _sparkle_tag(name: str) -> str:
    return f"{{{SPARKLE_NS}}}{name}"


def _version_tuple(value: str) -> tuple[int, ...]:
    if not VERSION_RE.fullmatch(value):
        raise AppcastValidationError(f"Invalid version string in appcast: {value!r}")
    return tuple(int(part) for part in value.split("."))


def _decode_ed25519_signature(value: str, label: str) -> bytes:
    try:
        decoded = base64.b64decode(value, validate=True)
    except (binascii.Error, ValueError) as exc:
        raise AppcastValidationError(f"{label} is not valid base64: {exc}") from exc
    if len(decoded) != 64:
        raise AppcastValidationError(f"{label} must decode to 64 bytes, got {len(decoded)}")
    return decoded


def parse_feed_text(xml_text: str) -> list[FeedItem]:
    try:
        root = ET.fromstring(xml_text)
    except ET.ParseError as exc:
        raise AppcastValidationError(f"Appcast XML is not well-formed: {exc}") from exc

    if root.tag != "rss":
        raise AppcastValidationError(f"Expected <rss> root in appcast, got <{root.tag}>")
    channels = root.findall("channel")
    if len(channels) != 1:
        raise AppcastValidationError(f"Expected exactly one <channel> element in appcast, found {len(channels)}")
    channel = channels[0]

    items: list[FeedItem] = []
    seen_versions: set[tuple[int, ...]] = set()
    seen_builds: set[int] = set()
    seen_identities: set[tuple[str, int]] = set()

    for item in channel.findall("item"):
        short_version = (item.findtext(_sparkle_tag("shortVersionString")) or "").strip()
        build_text = (item.findtext(_sparkle_tag("version")) or "").strip()
        if not short_version:
            raise AppcastValidationError("Appcast <item> missing sparkle:shortVersionString")
        version_key = _version_tuple(short_version)
        if not build_text.isdigit():
            raise AppcastValidationError(f"Appcast <item> has invalid sparkle:version: {build_text!r}")
        build = int(build_text)

        enclosures = item.findall("enclosure")
        if len(enclosures) != 1:
            raise AppcastValidationError(
                f"Appcast item {short_version} must have exactly one <enclosure>, found {len(enclosures)}"
            )
        enclosure = enclosures[0]
        url = enclosure.attrib.get("url", "")
        parsed_url = urllib.parse.urlparse(url)
        if parsed_url.scheme != "https" or not parsed_url.netloc:
            raise AppcastValidationError(f"Appcast item {short_version} has invalid enclosure URL: {url!r}")
        length_text = enclosure.attrib.get("length", "")
        if not length_text.isdigit() or int(length_text) <= 0:
            raise AppcastValidationError(f"Appcast item {short_version} has invalid enclosure length: {length_text!r}")
        length = int(length_text)

        signature = enclosure.attrib.get(_sparkle_tag("edSignature"), "")
        if not signature:
            raise AppcastValidationError(f"Appcast item {short_version} missing sparkle:edSignature")
        _decode_ed25519_signature(signature, f"sparkle:edSignature for {short_version}")

        identity = (short_version, build)
        if version_key in seen_versions:
            raise AppcastValidationError(f"Duplicate appcast short version: {short_version}")
        if build in seen_builds:
            raise AppcastValidationError(f"Duplicate appcast build number: {build}")
        if identity in seen_identities:
            raise AppcastValidationError(f"Duplicate appcast item: {identity}")

        seen_versions.add(version_key)
        seen_builds.add(build)
        seen_identities.add(identity)
        items.append(FeedItem(short_version=short_version, build=build, url=url, length=length, signature=signature))

    return items


def parse_feed_file(path: Path) -> list[FeedItem]:
    try:
        return parse_feed_text(path.read_text(encoding="utf-8"))
    except OSError as exc:
        raise AppcastValidationError(f"Unable to read appcast feed {path}: {exc}") from exc


def _app_public_key(info_plist_path: Path) -> str:
    try:
        with info_plist_path.open("rb") as plist_file:
            plist = plistlib.load(plist_file)
    except (OSError, plistlib.InvalidFileException) as exc:
        raise AppcastValidationError(f"Unable to read app Info.plist {info_plist_path}: {exc}") from exc

    public_key = plist.get("SUPublicEDKey")
    if not isinstance(public_key, str) or not public_key:
        raise AppcastValidationError("App Info.plist is missing SUPublicEDKey")
    try:
        decoded = base64.b64decode(public_key, validate=True)
    except (binascii.Error, ValueError) as exc:
        raise AppcastValidationError(f"Invalid SUPublicEDKey base64: {exc}") from exc
    if len(decoded) != 32:
        raise AppcastValidationError(f"Expected 32-byte SUPublicEDKey, got {len(decoded)} bytes")
    return public_key


def validate_feed(
    feed_items: list[FeedItem],
    previous_items: list[FeedItem] | None,
    *,
    target_version: str,
    target_build: int,
    target_tag: str,
    zip_path: Path,
    app_info_plist: Path,
    repository: str,
    signature_verifier: SignatureVerifier,
    previous_tag: str | None = None,
) -> int:
    if not target_version:
        raise AppcastValidationError("Target version is required")
    if not target_tag:
        raise AppcastValidationError("Target tag is required")
    if not repository or "/" not in repository:
        raise AppcastValidationError(f"Invalid repository identifier: {repository!r}")

    target_version_key = _version_tuple(target_version)
    public_key = _app_public_key(app_info_plist)
    expected_url = (
        f"https://github.com/{repository}/releases/download/{target_tag}/FetchFlow-{target_version}.zip"
    )

    try:
        zip_size = zip_path.stat().st_size
    except OSError as exc:
        raise AppcastValidationError(f"Unable to stat target archive {zip_path}: {exc}") from exc
    if zip_size <= 0:
        raise AppcastValidationError(f"Target archive is empty: {zip_path}")

    previous = previous_items or []
    normalized_previous_tag = previous_tag.strip() if previous_tag else ""
    if normalized_previous_tag:
        if not previous:
            raise AppcastValidationError(
                f"Previous published release {normalized_previous_tag} has an empty appcast feed"
            )
        download_marker = f"/releases/download/{normalized_previous_tag}/"
        if not any(download_marker in item.url for item in previous):
            raise AppcastValidationError(
                f"Previous appcast feed does not contain an item for published release {normalized_previous_tag}"
            )
    previous_by_identity = {item.identity: item for item in previous}
    if (target_version, target_build) in previous_by_identity:
        raise AppcastValidationError(
            f"Previous feed already contains target version/build {target_version} ({target_build})"
        )

    target_identity = (target_version, target_build)
    target_matches = [item for item in feed_items if item.identity == target_identity]
    if len(target_matches) != 1:
        raise AppcastValidationError(
            f"Generated appcast must contain exactly one target item for {target_version} "
            f"build {target_build}; found {len(target_matches)}"
        )
    target_item = target_matches[0]

    if target_item.url != expected_url:
        raise AppcastValidationError(
            f"Target enclosure URL mismatch: expected {expected_url!r}, got {target_item.url!r}"
        )
    if target_item.length != zip_size:
        raise AppcastValidationError(
            f"Target enclosure length mismatch: appcast has {target_item.length}, archive has {zip_size} bytes"
        )

    for other in feed_items:
        if other.identity == target_identity:
            continue
        if target_build <= other.build:
            raise AppcastValidationError(
                f"Target build {target_build} is not greater than existing appcast build {other.build} "
                f"({other.short_version})"
            )
        if target_version_key <= _version_tuple(other.short_version):
            raise AppcastValidationError(
                f"Target version {target_version} is not greater than existing appcast version {other.short_version}"
            )

    feed_by_identity = {item.identity: item for item in feed_items}
    for identity, previous_item in sorted(previous_by_identity.items()):
        if identity not in feed_by_identity:
            raise AppcastValidationError(f"Previous appcast item was dropped: {previous_item.short_version} ({previous_item.build})")
        current_item = feed_by_identity[identity]
        if current_item != previous_item:
            raise AppcastValidationError(
                f"Previous appcast item changed unexpectedly: {previous_item.short_version} ({previous_item.build})"
            )

    for identity, item in feed_by_identity.items():
        if identity == target_identity:
            continue
        if identity not in previous_by_identity:
            raise AppcastValidationError(
                f"Generated appcast contains unexpected extra item: {item.short_version} ({item.build})"
            )

    try:
        signature_valid = signature_verifier(public_key, zip_path, target_item.signature)
    except Exception as exc:  # signature verification must fail closed
        raise AppcastValidationError(f"Ed25519 signature verification failed: {exc}") from exc
    if not signature_valid:
        raise AppcastValidationError("Ed25519 signature verification failed for target archive")

    return len(feed_items)


def verify_with_swift(public_key_b64: str, zip_path: Path, signature_b64: str) -> bool:
    helper = Path(__file__).resolve().with_name("verify_sparkle_signature.swift")
    if not helper.is_file():
        raise AppcastValidationError(f"Missing signature verifier helper: {helper}")
    result = subprocess.run(
        ["swift", str(helper), "verify", public_key_b64, str(zip_path), signature_b64],
        check=False,
        capture_output=True,
        text=True,
    )
    if result.returncode != 0:
        detail = result.stderr.strip() or result.stdout.strip() or f"exit {result.returncode}"
        raise AppcastValidationError(detail)
    return True


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description="Validate a generated FetchFlow Sparkle appcast.")
    parser.add_argument("--feed", required=True, help="Generated appcast.xml path")
    parser.add_argument("--previous-feed", help="Previous published appcast.xml path (empty feed for first release)")
    parser.add_argument(
        "--previous-tag",
        default="",
        help="Highest published release tag; when set, previous feed must contain an item for that tag",
    )
    parser.add_argument("--target-version", required=True)
    parser.add_argument("--target-build", required=True, type=int)
    parser.add_argument("--target-tag", required=True)
    parser.add_argument("--zip", required=True, help="Target FetchFlow ZIP archive path")
    parser.add_argument("--app-info-plist", required=True, help="Built FetchFlow.app Info.plist path")
    parser.add_argument("--repository", required=True, help="owner/repository for expected download URL")
    args = parser.parse_args(argv[1:])

    try:
        feed_items = parse_feed_file(Path(args.feed))
        previous_items = parse_feed_file(Path(args.previous_feed)) if args.previous_feed else None
        count = validate_feed(
            feed_items,
            previous_items,
            target_version=args.target_version,
            target_build=args.target_build,
            target_tag=args.target_tag,
            zip_path=Path(args.zip),
            app_info_plist=Path(args.app_info_plist),
            repository=args.repository,
            signature_verifier=verify_with_swift,
            previous_tag=args.previous_tag,
        )
    except (AppcastValidationError, OSError, ET.ParseError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1

    print(
        f"Appcast validation passed: tag={args.target_tag}, version={args.target_version}, "
        f"build={args.target_build}, items={count}, signature=verified"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
