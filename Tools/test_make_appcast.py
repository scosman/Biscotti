#!/usr/bin/env python3
"""Unit tests for make_appcast.py. Run: python3 -m unittest discover -s Tools"""

import unittest
import xml.etree.ElementTree as ET

import make_appcast as appcast

NS = {"sparkle": appcast.SPARKLE_NS}


def make_release(**overrides) -> appcast.Release:
    values = {
        "short_version": "1.3.0",
        "build": "7",
        "minimum_system_version": "15.0",
        "length": 123456,
        "ed_signature": "c2lnbmF0dXJl+/==",
        "pub_date": "Mon, 14 Dec 2026 12:00:00 GMT",
    }
    values.update(overrides)
    return appcast.Release(**values)


def info_plist(**overrides) -> dict:
    info = {
        "CFBundleIdentifier": "net.scosman.biscotti",
        "CFBundleShortVersionString": "1.3.0",
        "CFBundleVersion": "7",
        "LSMinimumSystemVersion": "15.0",
        "SUPublicEDKey": "c2lnbmF0dXJlc2lnbmF0dXJlc2lnbmF0dXJlc2ln",
    }
    info.update(overrides)
    return {key: value for key, value in info.items() if value is not None}


class RenderAppcastTests(unittest.TestCase):
    def test_item_carries_versions_signature_and_latest_download_url(self):
        root = ET.fromstring(appcast.render_appcast(make_release()))
        item = root.find("channel/item")
        self.assertEqual(item.findtext("sparkle:version", namespaces=NS), "7")
        self.assertEqual(item.findtext("sparkle:shortVersionString", namespaces=NS), "1.3.0")
        self.assertEqual(item.findtext("sparkle:minimumSystemVersion", namespaces=NS), "15.0")
        self.assertEqual(item.findtext("sparkle:hardwareRequirements", namespaces=NS), "arm64")
        self.assertEqual(item.findtext("pubDate"), "Mon, 14 Dec 2026 12:00:00 GMT")

        enclosure = item.find("enclosure")
        self.assertEqual(
            enclosure.get("url"),
            "https://github.com/scosman/Biscotti/releases/latest/download/Biscotti.dmg",
        )
        self.assertEqual(enclosure.get("length"), "123456")
        self.assertEqual(enclosure.get("type"), "application/octet-stream")
        self.assertEqual(enclosure.get(f"{{{appcast.SPARKLE_NS}}}edSignature"), "c2lnbmF0dXJl+/==")

    def test_values_are_xml_escaped(self):
        root = ET.fromstring(appcast.render_appcast(make_release(short_version="1.3 <beta> & \"x\"")))
        self.assertEqual(
            root.findtext("channel/item/sparkle:shortVersionString", namespaces=NS),
            '1.3 <beta> & "x"',
        )

    def test_rendered_appcast_round_trips_through_live_build(self):
        self.assertEqual(appcast.live_build(appcast.render_appcast(make_release(build="42"))), 42)


class SignUpdateOutputTests(unittest.TestCase):
    def test_parses_signature_and_length(self):
        text = 'sparkle:edSignature="abc+/=" length="1623481"\n'
        self.assertEqual(appcast.parse_sign_update_output(text), ("abc+/=", 1623481))

    def test_rejects_unexpected_output(self):
        with self.assertRaises(ValueError):
            appcast.parse_sign_update_output("ERROR! Unable to find private key\n")


class InfoPlistTests(unittest.TestCase):
    def test_reads_versions_and_minimum_system(self):
        self.assertEqual(appcast.versions_from_info_plist(info_plist()), ("1.3.0", "7", "15.0"))

    def test_minimum_system_defaults_to_15(self):
        self.assertEqual(
            appcast.versions_from_info_plist(info_plist(LSMinimumSystemVersion=None))[2],
            "15.0",
        )

    def test_rejects_another_app(self):
        with self.assertRaises(ValueError):
            appcast.versions_from_info_plist(info_plist(CFBundleIdentifier="com.example.other"))

    def test_rejects_missing_or_non_numeric_build(self):
        for build in (None, "1.3.0", "abc"):
            with self.subTest(build=build), self.assertRaises(ValueError):
                appcast.versions_from_info_plist(info_plist(CFBundleVersion=build))

    def test_rejects_missing_or_placeholder_key(self):
        for key in (None, appcast.PLACEHOLDER_PUBLIC_KEY):
            with self.subTest(key=key), self.assertRaises(ValueError):
                appcast.versions_from_info_plist(info_plist(SUPublicEDKey=key))


class BuildIncreasesTests(unittest.TestCase):
    live = appcast.render_appcast(make_release(build="7"))

    def test_higher_build_passes(self):
        appcast.check_build_increases("8", self.live)

    def test_same_or_lower_build_fails(self):
        for build in ("7", "6"):
            with self.subTest(build=build), self.assertRaises(ValueError):
                appcast.check_build_increases(build, self.live)

    def test_no_live_appcast_passes(self):
        appcast.check_build_increases("1", None)


if __name__ == "__main__":
    unittest.main()
