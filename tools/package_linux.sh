#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUNDLE_DIR="${BUNDLE_DIR:-$ROOT/build/linux/x64/release/bundle}"
OUT_DIR="${OUT_DIR:-$ROOT/dist}"
APP_ID="com.olivosteam.olivos_companion"
APP_NAME="olivos-companion"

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

package_deb() {
  local root="$WORK/deb"
  local installed="$root/opt/olivos-companion"

  mkdir -p "$root/DEBIAN" "$installed" \
    "$root/usr/bin" \
    "$root/usr/share/applications" \
    "$root/usr/share/icons/hicolor/256x256/apps"

  cp -a "$BUNDLE_DIR/." "$installed/"
  ln -s "/opt/olivos-companion/olivos_companion" "$root/usr/bin/$APP_NAME"
  write_desktop_file "$root/usr/share/applications/$APP_NAME.desktop"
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
  done < <(ldd "$elf" 2>/dev/null | awk '/=> \// {print $3}')
}

package_appimage() {
  APPDIR="$WORK/AppDir"
  local appdir_app="$APPDIR/usr/lib/olivos-companion"
  local wpe_dir="/usr/lib/x86_64-linux-gnu/wpe-webkit-2.0"

  mkdir -p "$appdir_app" \
    "$APPDIR/usr/bin" \
    "$APPDIR/usr/lib/x86_64-linux-gnu" \
    "$APPDIR/usr/share/applications" \
    "$APPDIR/usr/share/icons/hicolor/256x256/apps"

  cp -a "$BUNDLE_DIR/." "$appdir_app/"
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

  write_desktop_file "$APPDIR/$APP_NAME.desktop" "AppRun"
  cp "$APPDIR/$APP_NAME.desktop" "$APPDIR/usr/share/applications/"
  cp "$ICON_SOURCE" "$APPDIR/$APP_NAME.png"
  cp "$ICON_SOURCE" "$APPDIR/usr/share/icons/hicolor/256x256/apps/$APP_NAME.png"

  cat > "$APPDIR/AppRun" <<'EOF'
#!/bin/sh
HERE="$(dirname "$(readlink -f "$0")")"
export LD_LIBRARY_PATH="$HERE/usr/lib/olivos-companion/lib:$HERE/usr/lib/x86_64-linux-gnu${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
export WEBKIT_EXEC_PATH="$HERE/usr/lib/x86_64-linux-gnu/wpe-webkit-2.0"
export WEBKIT_INJECTED_BUNDLE_PATH="$HERE/usr/lib/x86_64-linux-gnu/wpe-webkit-2.0/injected-bundle"
export XDG_DATA_DIRS="$HERE/usr/share:${XDG_DATA_DIRS:-/usr/local/share:/usr/share}"
exec "$HERE/usr/lib/olivos-companion/olivos_companion" "$@"
EOF
  chmod 755 "$APPDIR/AppRun"

  while IFS= read -r -d '' elf; do
    copy_library_dependencies "$elf"
  done < <(find "$appdir_app" "$APPDIR/usr/lib/x86_64-linux-gnu/wpe-webkit-2.0" \
    -type f -print0)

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
