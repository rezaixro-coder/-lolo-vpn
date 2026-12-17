#!/usr/bin/env bash
# Builds the Linux app's AppImage from the archive scripts/build-linux.sh
# made for this machine's processor: dist/LOLO-VPN-<version>-Linux-<arch>.tar.gz
# becomes dist/LOLO-VPN-<version>-Linux-<x86_64|aarch64>.AppImage, one file
# that runs where it is put, without installing.
#
# The AppImage holds the same lolo-vpn folder as the archive, so the app
# finds its core and the TUN service beside it as usual. What differs at run
# time is in the core and the app, which know they run from an AppImage by
# the APPIMAGE and APPDIR its runtime sets (core/internal/appimage):
# - the data stays in ~/.local/share/lolo-vpn, as for an installed copy;
# - an update puts the new AppImage in place of the file (the signed
#   release's checksums checked as for the archive);
# - the TUN service is installed and updated from a copy outside the
#   AppImage's mount, which root cannot read;
# - autostart starts the AppImage file;
# - the app adds itself to the applications menu, with its icon copied out
#   of the mount (app/lib/desktop/portable_entry.dart);
# - the tray icon's library comes along, for a system without one.
#
# appimagetool (https://github.com/AppImage/appimagetool) is downloaded for
# this processor unless APPIMAGETOOL names one; it runs extracted, so no
# FUSE is needed to build. Running the AppImage needs FUSE (fusermount, not
# libfuse2: appimagetool's runtime is static), or --appimage-extract-and-run
# where there is none, and GTK 3 as the archive does.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
version="$(sed -n 's/^version:[[:space:]]*\([0-9]*\.[0-9]*\.[0-9]*\).*/\1/p' "$root/app/pubspec.yaml")"
[ -n "$version" ] || { echo "no version in app/pubspec.yaml" >&2; exit 1; }
case "$(uname -m)" in
  x86_64 | amd64) arch=amd64 image_arch=x86_64 ;;
  aarch64 | arm64) arch=arm64 image_arch=aarch64 ;;
  *) echo "no Linux build for $(uname -m)" >&2; exit 1 ;;
esac
archive="$root/dist/LOLO-VPN-$version-Linux-$arch.tar.gz"
[ -f "$archive" ] || { echo "$archive is missing: run scripts/build-linux.sh first" >&2; exit 1; }
out="$root/dist/LOLO-VPN-$version-Linux-$image_arch.AppImage"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
tool="${APPIMAGETOOL:-}"
if [ -z "$tool" ]; then
  tool="$work/appimagetool"
  curl -fsSL --retry 3 -o "$tool" \
    "https://github.com/AppImage/appimagetool/releases/download/continuous/appimagetool-$image_arch.AppImage"
  chmod +x "$tool"
fi

dir="$work/AppDir"
mkdir -p "$dir"
tar -xzf "$archive" -C "$dir"
# The links under the names before 1.0.9 are for updates from those
# versions' installed copies; an AppImage never was one.
rm -f "$dir/lolo-vpn/lolo-legacy" "$dir/lolo-vpn/core/lolo-legacy-core"

# The tray icon's library and the ones it needs, from this machine (Ubuntu:
# libayatana-appindicator3-1), for a system without them: the app loads
# the system's own first (app/linux/runner/desktop_bridge.cc).
tray="$(ldconfig -p | awk '$1 == "libayatana-appindicator3.so.1" { print $NF; exit }')"
if [ -n "$tray" ]; then
  mkdir -p "$dir/usr/lib/tray"
  for lib in "$tray" $(ldd "$tray" | awk '$1 ~ /ayatana|dbusmenu/ { print $3 }'); do
    cp -L "$lib" "$dir/usr/lib/tray/$(basename "$lib")"
  done
  ls "$dir/usr/lib/tray"
elif [ -n "${CI:-}" ]; then
  echo "no libayatana-appindicator3 here: install libayatana-appindicator3-1" >&2
  exit 1
else
  echo "warning: no libayatana-appindicator3 here; the AppImage has no tray library of its own" >&2
fi

cat >"$dir/AppRun" <<'EOF'
#!/bin/sh
here="$(dirname "$(readlink -f "$0")")"
export LOLO_VPN_TRAY_LIBS="$here/usr/lib/tray"
exec "$here/lolo-vpn/lolo-vpn" "$@"
EOF
chmod 0755 "$dir/AppRun"
# The desktop entry and icon appimagetool requires; its id is the app's
# GtkApplication id, so desktops match the window to it.
cat >"$dir/com.lolo.vpn.desktop" <<'EOF'
[Desktop Entry]
Type=Application
Name=LOLO VPN
Comment=Free VPN through Mozilla's servers
Exec=lolo-vpn
Icon=lolo-vpn
Terminal=false
Categories=Network;
StartupWMClass=com.lolo.vpn
EOF
cp "$dir/lolo-vpn/data/app_icon.png" "$dir/lolo-vpn.png"

mkdir -p "$root/dist"
rm -f "$out"
ARCH="$image_arch" APPIMAGE_EXTRACT_AND_RUN=1 "$tool" --no-appstream "$dir" "$out"
chmod 0755 "$out"
echo "Built $out ($(du -h "$out" | cut -f1))"
