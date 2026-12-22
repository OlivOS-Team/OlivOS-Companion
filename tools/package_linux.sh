#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUNDLE_DIR="${BUNDLE_DIR:-$ROOT/build/linux/x64/release/bundle}"
OUT_DIR="${OUT_DIR:-$ROOT/dist}"
NOTICES_SOURCE="$ROOT/THIRD_PARTY_NOTICES.txt"
APP_ID="com.olivosteam.olivos_companion"
APP_NAME="olivos-companion"

# Debian's libWPEWebKit looks for helper processes under a fixed multiarch
# path. The AppImage rewrites that path to a /tmp symlink created by AppRun so
# the same library can run on distributions without /usr/lib/x86_64-linux-gnu.
WPE_ORIGINAL_DIR="/usr/lib/x86_64-linux-gnu/wpe-webkit-2.0"
WPE_RELOCATED_DIR="/tmp/olivos-wpe-webkit-2.0-4f3a2c1b9d0e4"
if [[ ${#WPE_ORIGINAL_DIR} -ne ${#WPE_RELOCATED_DIR} ]]; then
  echo "WPE relocation paths must have equal length" >&2
  exit 1
fi

if [[ -z "${PACKAGE_VERSION:-}" ]]; then
  PACKAGE_VERSION="$(sed -n 's/^version:[[:space:]]*\([^+]*\).*/\1/p' "$ROOT/pubspec.yaml" | head -n 1)"
fi
if [[ -z "$PACKAGE_VERSION" ]]; then
  echo "PACKAGE_VERSION is empty" >&2
  exit 1
fi
if [[ ! -x "$BUNDLE_DIR/olivos_companion" ]]; then
  echo "Linux bundle not found: $BUNDLE_DIR" >&2
  exit 1
fi

mkdir -p "$OUT_DIR"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

ICON_SOURCE="$BUNDLE_DIR/data/flutter_assets/assets/branding/olivos.png"
if [[ ! -f "$ICON_SOURCE" ]]; then
  echo "Application icon not found: $ICON_SOURCE" >&2
  exit 1
fi

write_desktop_file() {
  local destination="$1"
  local exec_name="${2:-$APP_NAME}"
  cat > "$destination" <<EOF
[Desktop Entry]
Type=Application
Name=OlivOS Companion
Name[zh_CN]=OlivOS 托盘
Comment=OlivOS WebUI multi-instance client
Comment[zh_CN]=OlivOS WebUI 多实例客户端
Exec=$exec_name %U
Icon=$APP_NAME
Terminal=false
Categories=Network;RemoteAccess;
StartupWMClass=$APP_ID
EOF
}

write_appstream_metainfo() {
  local destination="$1"
  local release_date
  release_date="$(date -u +%Y-%m-%d)"
  local RELEASE_DATE="$release_date"
  mkdir -p "$(dirname "$destination")"
  cat > "$destination" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<component type="desktop-application">
  <id>$APP_ID</id>
  <metadata_license>CC0-1.0</metadata_license>
  <project_license>AGPL-3.0-only</project_license>
  <name>OlivOS Companion</name>
  <name xml:lang="zh_CN">OlivOS 托盘</name>
  <summary>OlivOS WebUI multi-instance client</summary>
  <summary xml:lang="zh_CN">OlivOS WebUI 多实例客户端</summary>
  <description>
    <p>OlivOS Companion opens and switches between multiple OlivOS WebUI instances without modifying OlivOS.</p>
    <p xml:lang="zh_CN">OlivOS 托盘用于快速进入、切换甚至在本机搭建多个 OlivOS 实例。</p>
  </description>
  <launchable type="desktop-id">$APP_ID.desktop</launchable>
  <provides>
    <binary>olivos_companion</binary>
  </provides>
  <url type="homepage">https://github.com/OlivOS-Team/OlivOS-Companion</url>
  <developer id="com.olivosteam">
    <name>OlivOS-Team</name>
  </developer>
  <content_rating type="oars-1.1"/>
  <releases>
    <release version="$PACKAGE_VERSION" date="$RELEASE_DATE"/>
  </releases>
</component>
EOF
}

package_deb() {
  local root="$WORK/deb"
  local installed="$root/opt/olivos-companion"

  mkdir -p "$root/DEBIAN" "$installed" \
    "$root/usr/bin" \
    "$root/usr/share/applications" \
    "$root/usr/share/doc/$APP_NAME" \
    "$root/usr/share/icons/hicolor/256x256/apps"

  cp -a "$BUNDLE_DIR/." "$installed/"
  cp "$NOTICES_SOURCE" "$root/usr/share/doc/$APP_NAME/THIRD_PARTY_NOTICES.txt"
  ln -s "/opt/olivos-companion/olivos_companion" "$root/usr/bin/$APP_NAME"
  write_desktop_file "$root/usr/share/applications/$APP_ID.desktop"
  write_appstream_metainfo "$root/usr/share/metainfo/$APP_ID.appdata.xml"
  cp "$ICON_SOURCE" "$root/usr/share/icons/hicolor/256x256/apps/$APP_NAME.png"

  local installed_size
  installed_size="$(du -sk "$installed" | cut -f1)"

  cat > "$root/DEBIAN/control" <<EOF
Package: $APP_NAME
Version: $PACKAGE_VERSION
Section: net
Priority: optional
Architecture: amd64
Maintainer: OlivOS-Team <OlivOS-Team@users.noreply.github.com>
Installed-Size: $installed_size
Depends: libgtk-3-0t64, libwpewebkit-2.0-1, libwpebackend-fdo-1.0-1, libsecret-1-0
Homepage: https://github.com/OlivOS-Team/OlivOS-Companion
Description: OlivOS WebUI multi-instance client
 OlivOS Companion opens and switches between multiple OlivOS WebUI
 instances without modifying OlivOS.
EOF

  chmod 755 "$installed/olivos_companion"
  dpkg-deb --build --root-owner-group "$root" \
    "$OUT_DIR/${APP_NAME}_${PACKAGE_VERSION}_amd64.deb"
}

copy_library_dependencies() {
  local elf="$1"
  if ! file "$elf" | grep -q 'ELF'; then
    return
  fi

  local missing
  missing="$(ldd "$elf" 2>/dev/null | awk '/not found/ {print $1}')"
  if [[ -n "$missing" ]]; then
    echo "Missing shared libraries for $elf:" >&2
    echo "$missing" >&2
    exit 1
  fi

  while IFS= read -r library; do
    case "$(basename "$library")" in
      libc.so.*|libm.so.*|libmvec.so.*|libpthread.so.*|librt.so.*|libdl.so.*|libresolv.so.*|libutil.so.*|libnsl.so.*|libanl.so.*|libthread_db.so.*|ld-linux*)
        continue
        ;;
      libEGL.so.*|libGL.so.*|libGLX.so.*|libGLES*.so.*|libgbm.so.*|libdrm.so.*|libvulkan.so.*)
        # Graphics stacks and GPU drivers must come from the host.
        continue
        ;;
    esac
    local target="$APPDIR/usr/lib/x86_64-linux-gnu/$(basename "$library")"
    if [[ ! -e "$target" ]]; then
      cp -L "$library" "$target"
    fi
    if [[ -n "${BUNDLED_LIBS_FILE:-}" ]]; then
      printf '%s\n' "$library" >> "$BUNDLED_LIBS_FILE"
    fi
  done < <(ldd "$elf" 2>/dev/null | awk '/=> \// {print $3}')
}

copy_bundled_copyrights() {
  local dest="$APPDIR/usr/share/doc/$APP_NAME/third-party"
  mkdir -p "$dest"
  local pkg
  for pkg in libwpewebkit-2.0-1 libwpebackend-fdo-1.0-1 libwpe-1.0-1; do
    if [[ -f "/usr/share/doc/$pkg/copyright" ]]; then
      cp -f "/usr/share/doc/$pkg/copyright" "$dest/$pkg.copyright"
    fi
  done
  if [[ -f "${BUNDLED_LIBS_FILE:-}" ]] && command -v dpkg >/dev/null 2>&1; then
    sort -u "$BUNDLED_LIBS_FILE" | while IFS= read -r library; do
      pkg="$(dpkg -S "$library" 2>/dev/null | head -n 1 | cut -d: -f1 || true)"
      if [[ -n "$pkg" && -f "/usr/share/doc/$pkg/copyright" ]]; then
        cp -f "/usr/share/doc/$pkg/copyright" "$dest/$pkg.copyright"
      fi
    done
  fi
}

patch_wpe_library() {
  local library
  library="$(find "$APPDIR/usr/lib/x86_64-linux-gnu" -maxdepth 1 \
    -type f -name 'libWPEWebKit-2.0.so.*' | head -n 1)"
  if [[ -z "$library" ]]; then
    echo "libWPEWebKit-2.0.so was not bundled" >&2
    exit 1
  fi

  python3 - "$library" "$WPE_ORIGINAL_DIR" "$WPE_RELOCATED_DIR" <<'PY'
import sys
from pathlib import Path

path = Path(sys.argv[1])
old = sys.argv[2].encode()
new = sys.argv[3].encode()
if len(old) != len(new):
    raise SystemExit("relocation paths must have equal length")
data = path.read_bytes()
count = data.count(old)
if count == 0:
    raise SystemExit(f"WPE helper path not found in {path}")
path.write_bytes(data.replace(old, new))
print(f"patched {count} WPE helper path occurrence(s) in {path}")
PY
}

package_appimage() {
  APPDIR="$WORK/AppDir"
  local appdir_app="$APPDIR/usr/lib/olivos-companion"
  local wpe_dir="$WPE_ORIGINAL_DIR"

  mkdir -p "$appdir_app" \
    "$APPDIR/usr/bin" \
    "$APPDIR/usr/lib/x86_64-linux-gnu" \
    "$APPDIR/usr/share/applications" \
    "$APPDIR/usr/share/doc/$APP_NAME" \
    "$APPDIR/usr/share/icons/hicolor/256x256/apps"

  cp -a "$BUNDLE_DIR/." "$appdir_app/"
  cp "$NOTICES_SOURCE" "$APPDIR/THIRD_PARTY_NOTICES.txt"
  cp "$NOTICES_SOURCE" "$APPDIR/usr/share/doc/$APP_NAME/THIRD_PARTY_NOTICES.txt"
  ln -s "../lib/olivos-companion/olivos_companion" "$APPDIR/usr/bin/$APP_NAME"

  if [[ -d "$wpe_dir" ]]; then
    cp -a "$wpe_dir" "$APPDIR/usr/lib/x86_64-linux-gnu/"
  else
    echo "WPE WebKit helper directory not found: $wpe_dir" >&2
    exit 1
  fi
  if [[ -d /usr/share/wpe-webkit-2.0 ]]; then
    mkdir -p "$APPDIR/usr/share"
    cp -a /usr/share/wpe-webkit-2.0 "$APPDIR/usr/share/"
  fi

  write_desktop_file "$APPDIR/$APP_ID.desktop" "AppRun"
  cp "$APPDIR/$APP_ID.desktop" "$APPDIR/usr/share/applications/"
  write_appstream_metainfo "$APPDIR/usr/share/metainfo/$APP_ID.appdata.xml"
  cp "$ICON_SOURCE" "$APPDIR/$APP_NAME.png"
  cp "$ICON_SOURCE" "$APPDIR/usr/share/icons/hicolor/256x256/apps/$APP_NAME.png"

  cat > "$APPDIR/AppRun" <<'EOF'
#!/bin/sh
HERE="$(dirname "$(readlink -f "$0")")"
WPE_DIR="/tmp/olivos-wpe-webkit-2.0-4f3a2c1b9d0e4"
EXPECTED="$HERE/usr/lib/x86_64-linux-gnu/wpe-webkit-2.0"
if [ -L "$WPE_DIR" ] && [ "$(readlink "$WPE_DIR")" != "$EXPECTED" ]; then
  echo "Refusing to replace unexpected WPE path: $WPE_DIR" >&2
  exit 1
fi
if [ -e "$WPE_DIR" ] && [ ! -L "$WPE_DIR" ]; then
  echo "WPE path is not a symlink: $WPE_DIR" >&2
  exit 1
fi
rm -f "$WPE_DIR" 2>/dev/null || true
ln -s "$EXPECTED" "$WPE_DIR" || exit 1
export LD_LIBRARY_PATH="$HERE/usr/lib/olivos-companion/lib:$HERE/usr/lib/x86_64-linux-gnu${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
export WEBKIT_EXEC_PATH="$WPE_DIR"
export WEBKIT_INJECTED_BUNDLE_PATH="$WPE_DIR/injected-bundle"
export XDG_DATA_DIRS="$HERE/usr/share:${XDG_DATA_DIRS:-/usr/local/share:/usr/share}"
exec "$HERE/usr/lib/olivos-companion/olivos_companion" "$@"
EOF
  chmod 755 "$APPDIR/AppRun"

  BUNDLED_LIBS_FILE="$WORK/bundled_libs.txt"
  : > "$BUNDLED_LIBS_FILE"
  while IFS= read -r -d '' elf; do
    copy_library_dependencies "$elf"
  done < <(find "$APPDIR/usr/lib" -type f -print0)
  copy_bundled_copyrights

  patch_wpe_library

  local tool="$WORK/appimagetool"
  curl -fL --retry 3 --retry-delay 2 \
    -o "$tool" \
    "https://github.com/AppImage/appimagetool/releases/download/continuous/appimagetool-x86_64.AppImage"
  chmod 755 "$tool"

  ARCH=x86_64 "$tool" --appimage-extract-and-run "$APPDIR" \
    "$OUT_DIR/${APP_NAME}-${PACKAGE_VERSION}-x86_64.AppImage"
}

package_deb
package_appimage

ls -lh "$OUT_DIR"
