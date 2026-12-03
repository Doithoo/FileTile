#!/usr/bin/env python3
"""Check the Xcode and scripted release channels without private keys or network."""
import plistlib
import json
import subprocess
import re

from build_support import BUNDLE_ID, CONFIG, FEED_URL, ROOT


def main():
    # plutil accepts Xcode's trailing commas. Read the app target, whose
    # deployment setting takes precedence over the project-wide default.
    project = json.loads(subprocess.check_output([
        "plutil", "-convert", "json", "-o", "-", str(ROOT / "Filetile.xcodeproj/project.xcproj")
    ]))
    target, = [t for t in project["targets"] if t["name"] == CONFIG["product_name"]]
    settings = {**project["build-settings"], **target["build-settings"]}
    expected = {
        "MARKETING_VERSION": CONFIG["version"],
        "CURRENT_PROJECT_VERSION": str(CONFIG["build"]),
        "MACOSX_DEPLOYMENT_TARGET": CONFIG["minimum_system_version"],
        "PRODUCT_BUNDLE_IDENTIFIER": BUNDLE_ID,
        "PRODUCT_NAME": CONFIG["product_name"],
        "INFOPLIST_KEY_CFBundleDisplayName": CONFIG["product_name"],
        "EXECUTABLE_NAME": CONFIG["executable"],
        "CODE_SIGN_IDENTITY": CONFIG["code_signing_certificate_sha1"],
    }
    for key, value in expected.items():
        if settings.get(key) != value:
            raise SystemExit(f"{key}: expected {value}, found {settings.get(key)}")
    info = plistlib.loads((ROOT / "Filetile/Info.plist").read_bytes())
    for key, value in {"SUFeedURL": FEED_URL, "SUPublicEDKey": CONFIG["public_ed_key"],
                       "SURequireSignedFeed": True, "SUVerifyUpdateBeforeExtraction": True}.items():
        if info.get(key) != value:
            raise SystemExit(f"Unexpected Xcode updater setting: {key}")
    brand = CONFIG["product_name"]
    sources = ROOT / brand
    if brand != "Filetile" or CONFIG["repository"].split("/")[-1] != brand or CONFIG["executable"] != brand:
        raise SystemExit("Repository, product, and executable must use the canonical spelling: Filetile")
    if not {brand, brand + ".xcodeproj"} <= {p.name for p in ROOT.iterdir()}:
        raise SystemExit("Source and Xcode directory names must match the product, including case")
    for language in info["CFBundleLocalizations"]:
        table = sources / (language + ".lproj") / "InfoPlist.strings"
        strings = json.loads(subprocess.check_output(["plutil", "-convert", "json", "-o", "-", str(table)]))
        if not all(strings.get(k) == brand for k in ("CFBundleName", "CFBundleDisplayName")):
            raise SystemExit(f"Localized product name mismatch: {table}")
    # Only the actual upstream credit URL and the existing vault mount path
    # may carry a previous name in current application sources and translations.
    for source in (*sources.glob("*.swift"), *sources.glob("*.lproj/*.strings")):
        text = source.read_text().replace("https://github.com/davidpraznik/Filetor", "")
        if source.name == "VaultLibrary.swift":
            text = text.replace("/Volumes/FileTileVault-", "")
        if re.search("filetor", text, re.IGNORECASE) or "FileTile" in text:
            raise SystemExit(f"Retired product name in {source.relative_to(ROOT)}")
    if not (ROOT / "docs/releases" / (CONFIG["version"] + ".md")).is_file():
        raise SystemExit("Missing release notes for this version")
    print(f"Release configuration agrees: {CONFIG['version']} ({CONFIG['build']})")


if __name__ == "__main__":
    main()
