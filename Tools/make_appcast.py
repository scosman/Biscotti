#!/usr/bin/env python3
"""
Writes the Sparkle appcast.xml for a Biscotti release DMG.

Run (on the Mac holding the Sparkle EdDSA private key in its Keychain):
  make appcast DMG=path/to/Biscotti.dmg
or directly:
  python3 Tools/make_appcast.py path/to/Biscotti.dmg --sign-update .tools/sparkle-<v>/bin/sign_update

It mounts the DMG, reads the app's CFBundleShortVersionString /
CFBundleVersion / LSMinimumSystemVersion, signs the DMG with Sparkle's
`sign_update`, checks the build number is higher than the one in the live
appcast, and writes appcast.xml next to the DMG. Attach both files to the
GitHub release before publishing it. See specs/releasing.md.
"""

from __future__ import annotations

import argparse
import plistlib
import re
import subprocess
import sys
import tempfile
import urllib.error
import urllib.request
import xml.etree.ElementTree as ET
from dataclasses import dataclass
from email.utils import formatdate
from pathlib import Path
from xml.sax.saxutils import escape, quoteattr

BUNDLE_ID = "net.scosman.biscotti"
PLACEHOLDER_PUBLIC_KEY = "REPLACE_WITH_SPARKLE_PUBLIC_ED_KEY"
DMG_NAME = "Biscotti.dmg"
RELEASES = "https://github.com/scosman/Biscotti/releases"
FEED_URL = f"{RELEASES}/latest/download/appcast.xml"
DMG_URL = f"{RELEASES}/latest/download/{DMG_NAME}"
DEFAULT_MINIMUM_SYSTEM_VERSION = "15.0"
SPARKLE_NS = "http://www.andymatuschak.org/xml-namespaces/sparkle"


@dataclass(frozen=True)
class Release:
    short_version: str
    build: str
    minimum_system_version: str
    length: int
    ed_signature: str
    pub_date: str


def versions_from_info_plist(info: dict) -> tuple[str, str, str]:
    """Returns (short version, build, minimum macOS) from an app Info.plist."""
    if info.get("CFBundleIdentifier") != BUNDLE_ID:
        raise ValueError(f"app in DMG is {info.get('CFBundleIdentifier')!r}, expected {BUNDLE_ID}")
    key = info.get("SUPublicEDKey")
    if not key or key == PLACEHOLDER_PUBLIC_KEY:
        raise ValueError("app's SUPublicEDKey is missing or still the placeholder; paste the key from generate_keys into App/Resources/Info.plist and rebuild (specs/releasing.md)")
    short = info.get("CFBundleShortVersionString")
    build = info.get("CFBundleVersion")
    if not short or not build:
        raise ValueError("app Info.plist lacks CFBundleShortVersionString or CFBundleVersion")
    if not str(build).isdigit():
        raise ValueError(f"CFBundleVersion {build!r} must be a whole number (bump it every release)")
    minimum = info.get("LSMinimumSystemVersion") or DEFAULT_MINIMUM_SYSTEM_VERSION
    return str(short), str(build), str(minimum)


def parse_sign_update_output(text: str) -> tuple[str, int]:
    """Parses `sparkle:edSignature="..." length="..."` from sign_update."""
    signature = re.search(r'sparkle:edSignature="([^"]+)"', text)
    length = re.search(r'\blength="(\d+)"', text)
    if not signature or not length:
        raise ValueError(f"unexpected sign_update output: {text.strip()!r}")
    return signature.group(1), int(length.group(1))


def live_build(appcast_xml: str) -> int | None:
    """The highest sparkle:version in an appcast, or None if it has none."""
    root = ET.fromstring(appcast_xml)
    builds = [
        int(node.text.strip())
        for node in root.iter(f"{{{SPARKLE_NS}}}version")
        if node.text and node.text.strip().isdigit()
    ]
    return max(builds) if builds else None


def check_build_increases(new_build: str, live_appcast_xml: str | None) -> None:
    """Sparkle only offers an update whose build is higher than the installed one."""
    if live_appcast_xml is None:
        return
    previous = live_build(live_appcast_xml)
    if previous is not None and int(new_build) <= previous:
        raise ValueError(
            f"CFBundleVersion {new_build} is not higher than the live appcast's {previous}; "
            "bump CURRENT_PROJECT_VERSION in App/project.yml and rebuild"
        )


def render_appcast(release: Release) -> str:
    """The appcast XML for a single release."""
    short = escape(release.short_version)
    return f"""<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="{SPARKLE_NS}">
  <channel>
    <title>Biscotti</title>
    <link>{escape(FEED_URL)}</link>
    <description>Biscotti releases</description>
    <language>en</language>
    <item>
      <title>Version {short}</title>
      <link>{escape(RELEASES)}</link>
      <sparkle:version>{escape(release.build)}</sparkle:version>
      <sparkle:shortVersionString>{short}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>{escape(release.minimum_system_version)}</sparkle:minimumSystemVersion>
      <sparkle:hardwareRequirements>arm64</sparkle:hardwareRequirements>
      <pubDate>{escape(release.pub_date)}</pubDate>
      <enclosure url={quoteattr(DMG_URL)} length="{release.length}" type="application/octet-stream" sparkle:edSignature={quoteattr(release.ed_signature)}/>
    </item>
  </channel>
</rss>
"""


# MARK: - macOS-only steps (not unit tested)


def read_app_info_plist(dmg: Path) -> dict:
    with tempfile.TemporaryDirectory() as mount:
        subprocess.run(
            ["hdiutil", "attach", str(dmg), "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount],
            check=True,
            stdout=subprocess.DEVNULL,
        )
        try:
            apps = sorted(Path(mount).glob("*.app"))
            if len(apps) != 1:
                raise ValueError(f"expected one .app in {dmg}, found {[a.name for a in apps]}")
            with open(apps[0] / "Contents/Info.plist", "rb") as handle:
                return plistlib.load(handle)
        finally:
            subprocess.run(["hdiutil", "detach", mount, "-quiet"], check=True)


def fetch_live_appcast() -> str | None:
    """The currently published appcast, or None before the first one ships."""
    try:
        with urllib.request.urlopen(FEED_URL, timeout=30) as response:
            return response.read().decode("utf-8")
    except urllib.error.HTTPError as error:
        if error.code == 404:
            return None
        raise


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("dmg", type=Path, help=f"the notarized release DMG (named {DMG_NAME})")
    parser.add_argument("--sign-update", required=True, help="path to Sparkle's sign_update tool")
    parser.add_argument("--output", type=Path, help="where to write appcast.xml (default: next to the DMG)")
    args = parser.parse_args()

    dmg = args.dmg.resolve()
    if dmg.name != DMG_NAME:
        raise SystemExit(f"error: the DMG must be named {DMG_NAME} (the appcast points at releases/latest/download/{DMG_NAME})")

    try:
        short, build, minimum = versions_from_info_plist(read_app_info_plist(dmg))
        check_build_increases(build, fetch_live_appcast())
        signed = subprocess.run([args.sign_update, str(dmg)], check=True, capture_output=True, text=True)
        signature, length = parse_sign_update_output(signed.stdout)
    except (ValueError, urllib.error.URLError) as error:
        raise SystemExit(f"error: {error}") from error
    except subprocess.CalledProcessError as error:
        raise SystemExit(f"error: {' '.join(error.cmd)} failed: {(error.stderr or '').strip()}") from error

    release = Release(
        short_version=short,
        build=build,
        minimum_system_version=minimum,
        length=length,
        ed_signature=signature,
        pub_date=formatdate(usegmt=True),
    )
    output = args.output or dmg.with_name("appcast.xml")
    output.write_text(render_appcast(release), encoding="utf-8")
    print(f"Wrote {output} for Biscotti {short} (build {build}).")
    print(f"Attach {output.name} and {DMG_NAME} to the GitHub release, then publish it.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
