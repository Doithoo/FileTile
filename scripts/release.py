#!/usr/bin/env python3
"""Prepare and publish signed Filetile releases to Doithoo/Filetile."""
import argparse
import code_signing
from datetime import datetime, timezone
from email.utils import format_datetime
import hashlib
import json
import os
from pathlib import Path
import platform
import plistlib
import subprocess
import sys
import tempfile
import urllib.request
import urllib.parse
import xml.etree.ElementTree as ET

from build_support import APP_PATH, BUNDLE_ID, CONFIG, EXECUTABLE, PRODUCT_NAME, ROOT, adhoc_build, sparkle

SPARKLE_NS = "http://www.andymatuschak.org/xml-namespaces/sparkle"
ET.register_namespace("sparkle", SPARKLE_NS)


def run(*args, **kwargs):
    return subprocess.run(list(args), cwd=ROOT, check=True, **kwargs)


def capture(*args):
    return subprocess.check_output(list(args), cwd=ROOT, text=True).strip()


DMG_NAME = f"{PRODUCT_NAME}-arm64.dmg"  # Stable filename for releases/latest/download.


def make_dmg(archive, destination):
    """Package the signed ZIP's exact app for drag-to-Applications installation."""
    with tempfile.TemporaryDirectory() as directory:
        temp = Path(directory)
        contents = temp / "contents"
        contents.mkdir()
        run("ditto", "-x", "-k", str(archive), str(contents))
        app = contents / f"{PRODUCT_NAME}.app"
        if set(contents.iterdir()) != {app}:
            raise RuntimeError("Expected exactly one application in the release archive")
        code_signing.verify(app)
        (contents / "Applications").symlink_to("/Applications")
        image = temp / DMG_NAME
        run("hdiutil", "create", "-quiet", "-format", "UDZO", "-fs", "HFS+",
            "-volname", PRODUCT_NAME, "-srcfolder", str(contents), str(image))
        run("hdiutil", "verify", "-quiet", str(image))
        mount = temp / "mounted"
        mount.mkdir()
        run("hdiutil", "attach", "-quiet", "-readonly", "-nobrowse", "-mountpoint", str(mount), str(image))
        try:
            if os.readlink(mount / "Applications") != "/Applications":
                raise RuntimeError("Invalid Applications shortcut on the disk image")
            code_signing.verify(mount / app.name)
            run("diff", "-qr", "--no-dereference", str(app), str(mount / app.name))
        finally:
            run("hdiutil", "detach", "-quiet", str(mount))
        # The output may be on another volume.
        run("ditto", str(image), str(destination))


def github_notes(notes, tag):
    url = f"https://github.com/{CONFIG['repository']}/releases/download/{tag}/{DMG_NAME}"
    return (f"**[下载 Mac 版（Apple 芯片） / Download for Mac (Apple silicon)]({url})**\n\n"
            f"打开 DMG，将 **{PRODUCT_NAME}** 拖入 **Applications（应用程序）**。  \n"
            f"Open the DMG and drag **{PRODUCT_NAME}** into **Applications**.\n\n"
            "首次打开：本应用未经 Apple 公证。如果 macOS 提示无法验证开发者，且你信任此下载，"
            "请在尝试打开后前往 **系统设置 → 隐私与安全性 → 安全性 → 仍要打开** 并确认。  \n"
            "First launch: this app is not notarized by Apple. If macOS cannot verify the developer "
            "and you trust this download, try opening the app, then choose "
            "**System Settings → Privacy & Security → Security → Open Anyway** and confirm.\n\n" + notes)


def make_feed(archive, signature, notes, destination, *, version=None, build=None, download_url=None):
    version = version or CONFIG["version"]
    tag = "v" + version
    feed = ET.Element("rss", {"version": "2.0"})
    channel = ET.SubElement(feed, "channel")
    ET.SubElement(channel, "title").text = PRODUCT_NAME
    ET.SubElement(channel, "link").text = f"https://github.com/{CONFIG['repository']}/releases"
    item = ET.SubElement(channel, "item")
    ET.SubElement(item, "title").text = f"{PRODUCT_NAME} {version}"
    ET.SubElement(item, "pubDate").text = format_datetime(datetime.now(timezone.utc))
    ET.SubElement(item, f"{{{SPARKLE_NS}}}version").text = str(build or CONFIG["build"])
    ET.SubElement(item, f"{{{SPARKLE_NS}}}shortVersionString").text = version
    ET.SubElement(item, f"{{{SPARKLE_NS}}}minimumSystemVersion").text = CONFIG["minimum_system_version"]
    ET.SubElement(item, f"{{{SPARKLE_NS}}}hardwareRequirements").text = "arm64"
    ET.SubElement(item, "description", {f"{{{SPARKLE_NS}}}format": "plain-text"}).text = notes
    url = download_url or f"https://github.com/{CONFIG['repository']}/releases/download/{tag}/{archive.name}"
    ET.SubElement(item, "enclosure", {"url": url, "type": "application/octet-stream",
                                     "length": str(archive.stat().st_size), f"{{{SPARKLE_NS}}}edSignature": signature})
    ET.indent(feed)
    ET.ElementTree(feed).write(destination, encoding="utf-8", xml_declaration=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--publish", action="store_true", help="Publish the prepared release to Doithoo/Filetile")
    parser.add_argument("--notes", type=Path, default=ROOT / "docs/releases" / (CONFIG["version"] + ".md"))
    args = parser.parse_args()
    if CONFIG["repository"] != "Doithoo/Filetile":
        raise RuntimeError("This release script is restricted to the Filetile repository")
    if platform.machine() != "arm64":
        raise RuntimeError("This release channel currently targets Apple Silicon")
    if capture("git", "status", "--porcelain"):
        raise RuntimeError("Commit the intended changes before preparing or publishing a release")
    if adhoc_build():
        raise RuntimeError("Releases require the persistent code signing identity")
    run(sys.executable, "scripts/check_release_settings.py")
    revision = capture("git", "rev-parse", "HEAD")
    output = ROOT / ".build/releases" / CONFIG["version"]
    tag = "v" + CONFIG["version"]
    archive = output / f"{PRODUCT_NAME}-{CONFIG['version']}-arm64.zip"
    dmg = output / DMG_NAME
    feed = output / "appcast.xml"
    manifest = output / "release.json"
    notes = args.notes.read_text()
    dependency = sparkle()
    sign = str(dependency / "bin/sign_update")
    account = CONFIG["signing_account"]
    public_key = capture(str(dependency / "bin/generate_keys"), "--account", account, "-p")
    if public_key != CONFIG["public_ed_key"]:
        raise RuntimeError("The local signing key does not match this release channel")
    if not args.publish:
        run(sys.executable, "scripts/test-signing.py")
        run(sys.executable, "scripts/build.py", "--test")
        run(sys.executable, "scripts/build.py")
        app = APP_PATH
        designated = code_signing.verify(app)
        info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
        assert info["CFBundleName"] == PRODUCT_NAME
        assert info["CFBundleDisplayName"] == PRODUCT_NAME
        assert info["CFBundleExecutable"] == EXECUTABLE
        assert info["CFBundleIdentifier"] == BUNDLE_ID
        assert info["CFBundleShortVersionString"] == CONFIG["version"]
        assert info["CFBundleVersion"] == str(CONFIG["build"])
        output.mkdir(parents=True, exist_ok=True)
        archive.unlink(missing_ok=True)
        # ditto preserves framework symlinks and signatures, without copying extended attributes.
        run("ditto", "-c", "-k", "--keepParent", "--norsrc", "--noextattr", str(app), str(archive))
        signature = capture(sign, "--account", account, "-p", str(archive))
        run(sign, "--account", account, "--verify", str(archive), signature)
        make_dmg(archive, dmg)
        make_feed(archive, signature, notes, feed)
        run(sign, "--account", account, str(feed))
        run(sign, "--account", account, "--verify", str(feed))
        (output / "release-notes.md").write_text(notes)
        hashes = {p.name: hashlib.sha256(p.read_bytes()).hexdigest() for p in [archive, dmg, feed, output / "release-notes.md"]}
        (output / "SHA256SUMS").write_text("".join(f"{digest}  {name}\n" for name, digest in hashes.items()))
        bundle_bytes = sum(p.stat().st_size for p in app.rglob("*") if not p.is_symlink() and p.is_file())
        print(f"Size (bytes): bundle files {bundle_bytes:,}, download {archive.stat().st_size:,}")
        manifest.write_text(json.dumps({"bundle_bytes": bundle_bytes, "download_bytes": archive.stat().st_size,
                                        "commit": revision, "version": CONFIG["version"], "build": CONFIG["build"],
                                        "designated_requirement": designated, "archive_signature": signature, "files": hashes}, indent=2) + "\n")
        print(f"Prepared and verified {output}. Publish with: python3 scripts/release.py --publish")
        return
    prepared = json.loads(manifest.read_text())
    if prepared["commit"] != revision or prepared["version"] != CONFIG["version"]:
        raise RuntimeError("Prepared release does not match HEAD; prepare it again")
    if prepared.get("designated_requirement") != code_signing.requirement():
        raise RuntimeError("Prepared release code identity does not match the configured certificate")
    if dmg.name not in prepared["files"]:
        raise RuntimeError("Prepared release has no verified installer; prepare it again")
    for name, expected in prepared["files"].items():
        if hashlib.sha256((output / name).read_bytes()).hexdigest() != expected:
            raise RuntimeError(f"Prepared release asset changed: {name}")
    run(sign, "--account", account, "--verify", str(archive), prepared["archive_signature"])
    run(sign, "--account", account, "--verify", str(feed))
    repo = CONFIG["repository"]
    # HEAD must already be pushed, so the release always points to reviewable source.
    remote = capture("gh", "api", f"repos/{repo}/commits/{revision}", "--jq", ".sha")
    if remote != revision:
        raise RuntimeError("Push the release commit to the Filetile repository first")
    releases = json.loads(capture("gh", "api", f"repos/{repo}/releases?per_page=100"))
    for release in releases:
        if not release["draft"] and release["tag_name"] == tag:
            raise RuntimeError("This release is already published; increment version and build for a new release")
    # Prevent downgrade of the stable feed; the existing feed is public and small.
    published = [release for release in releases if not release["draft"] and not release["prerelease"]]
    if published:
        with urllib.request.urlopen(f"https://github.com/{repo}/releases/latest/download/appcast.xml", timeout=30) as response:
            existing = ET.fromstring(response.read())
        builds = [int(element.text) for element in existing.iter(f"{{{SPARKLE_NS}}}version")]
        if not builds or CONFIG["build"] <= max(builds):
            raise RuntimeError("The release build must be greater than every published build")
    title = f"{PRODUCT_NAME} {CONFIG['version']}"
    # Unpublished drafts can expose an autogenerated tag. Use their stable ID
    # throughout, and send tag_name whenever editing so it cannot be cleared.
    candidates = [release for release in releases if release["tag_name"] == tag or (release["draft"] and release["name"] == title)]
    if len(candidates) > 1:
        raise RuntimeError("Multiple matching drafts exist; resolve them before publishing")
    fields = {"tag_name": tag, "target_commitish": revision, "draft": True, "name": title,
              "body": github_notes((output / "release-notes.md").read_text(), tag), "prerelease": False}
    if candidates:
        draft = candidates[0]
    else:
        response = run("gh", "api", f"repos/{repo}/releases", "--method", "POST", "--input", "-",
                       input=json.dumps(fields), text=True, capture_output=True)
        draft = json.loads(response.stdout)
    if not draft["draft"]:
        raise RuntimeError("The release was published concurrently; do not overwrite its assets")
    release_id = draft["id"]
    run("gh", "api", f"repos/{repo}/releases/{release_id}", "--method", "PATCH", "--input", "-",
        input=json.dumps(fields), text=True, capture_output=True)
    assets_by_name = {asset["name"]: asset for asset in draft.get("assets", [])}
    uploads = [(dmg, "application/x-apple-diskimage"), (archive, "application/zip"),
               (feed, "application/xml"), (output / "SHA256SUMS", "text/plain")]
    for path, content_type in uploads:
        if path.name in assets_by_name:
            run("gh", "api", f"repos/{repo}/releases/assets/{assets_by_name[path.name]['id']}", "--method", "DELETE", capture_output=True)
        upload_url = f"https://uploads.github.com/repos/{repo}/releases/{release_id}/assets?" + urllib.parse.urlencode({"name": path.name})
        run("gh", "api", upload_url, "--method", "POST", "-H", f"Content-Type: {content_type}", "--input", str(path), capture_output=True)
    uploaded = json.loads(capture("gh", "api", f"repos/{repo}/releases/{release_id}"))
    assets = {a["name"]: a for a in uploaded["assets"]}
    for path, _ in uploads:
        asset = assets.get(path.name)
        if not asset or asset["size"] != path.stat().st_size:
            raise RuntimeError("Uploaded assets are incomplete; release remains a draft")
        digest = asset.get("digest")
        if digest and digest != "sha256:" + hashlib.sha256(path.read_bytes()).hexdigest():
            raise RuntimeError("Uploaded asset checksum mismatch; release remains a draft")
    fields.update({"draft": False, "make_latest": "true"})
    run("gh", "api", f"repos/{repo}/releases/{release_id}", "--method", "PATCH", "--input", "-",
        input=json.dumps(fields), text=True, capture_output=True)
    print(f"Published https://github.com/{repo}/releases/tag/{tag}")


if __name__ == "__main__":
    main()
