#!/usr/bin/env python3
"""Check the Xcode and scripted release channels without private keys or network."""
import plistlib
import json
import subprocess

from build_support import BUNDLE_ID, CONFIG, FEED_URL, ROOT


def main():
    # plutil accepts Xcode's trailing commas. Read the app target, whose
    # deployment setting takes precedence over the project-wide default.
    project = json.loads(subprocess.check_output([
        "plutil", "-convert", "json", "-o", "-", str(ROOT / "FileTile.xcodeproj/project.xcproj")
    ]))
    target, = [t for t in project["targets"] if t["name"] == CONFIG["product_name"]]
    settings = {**project["build-settings"], **target["build-settings"]}
    expected = {
        "MARKETING_VERSION": CONFIG["version"],
        "CURRENT_PROJECT_VERSION": str(CONFIG["build"]),
        "MACOSX_DEPLOYMENT_TARGET": CONFIG["minimum_system_version"],
        "PRODUCT_BUNDLE_IDENTIFIER": BUNDLE_ID,
        "PRODUCT_NAME": CONFIG["product_name"],
        "EXECUTABLE_NAME": CONFIG["executable"],
        "CODE_SIGN_IDENTITY": CONFIG["code_signing_certificate_sha1"],
    }
    for key, value in expected.items():
        if settings.get(key) != value:
            raise SystemExit(f"{key}: expected {value}, found {settings.get(key)}")
    info = plistlib.loads((ROOT / "Filetor/Info.plist").read_bytes())
    for key, value in {"SUFeedURL": FEED_URL, "SUPublicEDKey": CONFIG["public_ed_key"],
                       "SURequireSignedFeed": True, "SUVerifyUpdateBeforeExtraction": True}.items():
        if info.get(key) != value:
            raise SystemExit(f"Unexpected Xcode updater setting: {key}")
    if not (ROOT / "docs/releases" / (CONFIG["version"] + ".md")).is_file():
        raise SystemExit("Missing release notes for this version")
    print(f"Release configuration agrees: {CONFIG['version']} ({CONFIG['build']})")


if __name__ == "__main__":
    main()
