"""Shared release configuration and a checksum-pinned native dependency."""
import hashlib
import json
import os
import subprocess
import tempfile
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
CONFIG = json.loads((ROOT / "scripts/release-config.json").read_text())
# Keep this identity stable: existing toolbar settings and updates depend on it.
BUNDLE_ID = "com.doithoo.Filetor.personal"
FEED_URL = f"https://github.com/{CONFIG['repository']}/releases/latest/download/appcast.xml"

PRODUCT_NAME = CONFIG["product_name"]
EXECUTABLE = CONFIG["executable"]
BUILD_DIR = ROOT / ".build/pro"
APP_PATH = BUILD_DIR / f"{PRODUCT_NAME}.app"


def adhoc_build():
    # Existing contributor scripts must never accidentally select the release key.
    return any(os.environ.get(key) == "1" for key in ("FILETILE_ADHOC_BUILD", "FILETOR_ADHOC_BUILD"))


def macos_sdk():
    # Some CLT SDKs declare SwiftUI macros without shipping their compiler
    # plugin. Honor a caller's choice, then prefer the known local 26.5 SDK.
    if os.environ.get("SDKROOT"):
        return os.environ["SDKROOT"]
    stable = Path("/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk")
    return str(stable) if stable.is_dir() else subprocess.check_output(
        ["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()


def sparkle():
    version = CONFIG["sparkle_version"]
    directory = ROOT / ".build/dependencies" / f"Sparkle-{version}"
    directory.mkdir(parents=True, exist_ok=True)
    archive = directory / f"Sparkle-{version}.tar.xz"
    if not archive.exists():
        url = f"https://github.com/sparkle-project/Sparkle/releases/download/{version}/{archive.name}"
        with tempfile.NamedTemporaryFile(dir=directory, delete=False) as pending:
            pending_path = Path(pending.name)
        try:
            urllib.request.urlretrieve(url, pending_path)
            if hashlib.sha256(pending_path.read_bytes()).hexdigest() != CONFIG["sparkle_sha256"]:
                raise RuntimeError("Sparkle download failed SHA-256 verification")
            pending_path.replace(archive)
        finally:
            pending_path.unlink(missing_ok=True)
    if hashlib.sha256(archive.read_bytes()).hexdigest() != CONFIG["sparkle_sha256"]:
        raise RuntimeError("Cached Sparkle archive failed SHA-256 verification")
    # Re-extract the verified distribution to avoid trusting a modified cached binary.
    subprocess.run(["tar", "-xJf", str(archive), "-C", str(directory)], check=True)
    return directory
