#!/usr/bin/env python3
"""Prints an AltStore / SideStore source (v2 format) for one PaperVoice release.

Usage: VERSION=1.2.0 BUILD=7 REPO=owner/PaperVoice OWNER=owner altstore-source.py PaperVoice.ipa
Called by .github/workflows/release.yml; the file is uploaded next to the IPA so the stable URL
https://github.com/<repo>/releases/latest/download/altstore-source.json always lists the newest build.
"""
import datetime
import json
import os
import pathlib
import sys

ipa = pathlib.Path(sys.argv[1])
version = os.environ["VERSION"]
repo = os.environ["REPO"]
owner = os.environ.get("OWNER", repo.split("/")[0])
raw = f"https://raw.githubusercontent.com/{repo}/main"

source = {
    "name": "PaperVoice",
    "identifier": f"io.github.{owner.lower()}.papervoice",
    "subtitle": "Listen to research papers and books.",
    "iconURL": f"{raw}/docs/images/icon-light.png",
    "website": "https://papervoice-app.github.io",
    "tintColor": "#3B82F6",
    "apps": [
        {
            "name": "PaperVoice",
            "bundleIdentifier": "local.papervoice.app",
            "developerName": owner,
            "subtitle": "Papers and books, read aloud on-device.",
            "localizedDescription": (
                "Import arXiv papers, PDFs and EPUB books. PaperVoice rebuilds them into a clean "
                "reading view and reads them aloud with an on-device neural voice, including "
                "formulas, tables and abbreviations. Everything runs on the phone."
            ),
            "iconURL": f"{raw}/docs/images/icon-light.png",
            "tintColor": "#3B82F6",
            "category": "education",
            "screenshots": [],
            "versions": [
                {
                    "version": version,
                    "buildVersion": os.environ.get("BUILD", "1"),
                    "date": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
                    "localizedDescription": f"See https://github.com/{repo}/releases/tag/v{version}",
                    "downloadURL": f"https://github.com/{repo}/releases/download/v{version}/PaperVoice.ipa",
                    "size": ipa.stat().st_size,
                    "minOSVersion": "26.0",
                }
            ],
            "appPermissions": {"entitlements": [], "privacy": {}},
        }
    ],
    "news": [],
}
json.dump(source, sys.stdout, indent=2)
print()
