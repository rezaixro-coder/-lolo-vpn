#!/usr/bin/env python3
"""Writes .github/manifest.json for a release: the version every app offers
(the update notice on Home), with its files on GitHub. The relays and warp
sections stay as they are.

    python3 scripts/make-manifest.py VERSION OWNER/REPO
"""
import json
import os
import sys

version, repo = sys.argv[1], sys.argv[2]
path = os.path.join(os.path.dirname(__file__), "..", ".github", "manifest.json")
try:
    with open(path, encoding="utf-8") as f:
        manifest = json.load(f)
except FileNotFoundError:
    manifest = {}


def files(names):
    return {key: {"file": "LOLO-VPN-" + name} for key, name in names.items()}


android = {
    "version": version,
    "mandatory": False,
    "downloads": files({arch: f"Android-{arch}.apk" for arch in ("universal", "arm64-v8a", "armeabi-v7a", "x86_64")}),
}
platforms = {
    "android": {"stable": android, "latest": android},
    "windows": {
        "version": version,
        "mandatory": False,
        "downloads": files({"installer-x64": "Windows-Setup-x64.exe", "archive-x64": "Windows-x64.zip"}),
    },
    "linux": {
        "version": version,
        "mandatory": False,
        "downloads": files({
            "amd64": "Linux-amd64.tar.gz",
            "arm64": "Linux-arm64.tar.gz",
            "appimage-amd64": "Linux-x86_64.AppImage",
            "appimage-arm64": "Linux-aarch64.AppImage",
            "deb-amd64": "Linux-amd64.deb",
            "deb-arm64": "Linux-arm64.deb",
            "rpm-amd64": "Linux-x86_64.rpm",
            "rpm-arm64": "Linux-aarch64.rpm",
        }),
    },
    "macos": {
        "version": version,
        "mandatory": False,
        "downloads": files({"installer": "macOS.dmg", "archive": "macOS.tar.gz"}),
    },
}
releases = manifest.get("releases") or {}
releases[version] = {
    "release_url": f"https://github.com/{repo}/releases/tag/v{version}",
    "base_url": f"https://github.com/{repo}/releases/download/v{version}/",
    "checksums_file": "SHA256SUMS.txt",
    "signature_file": "SHA256SUMS.txt.sig",
}
# The last few releases are enough.
releases = dict(sorted(releases.items(), key=lambda kv: [int(p) for p in kv[0].split(".")])[-6:])
out = {"releases": releases, "platforms": platforms}
for key in ("relays", "warp", "announcements"):
    if key in manifest:
        out[key] = manifest[key]
with open(path, "w", encoding="utf-8") as f:
    json.dump(out, f, indent=2, ensure_ascii=False)
    f.write("\n")
print(f"manifest: {version}")
