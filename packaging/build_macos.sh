#!/usr/bin/env bash
# Build Lets Learn.app and a single-step macOS .pkg installer.
# Must be run ON a Mac (PyInstaller, pkgbuild, and productbuild require macOS).
# Usage: bash packaging/build_macos.sh
# Signing & notarization (all 3 required when REQUIRE_SIGNING=1):
#   export CODESIGN_IDENTITY="Developer ID Application: Name (TEAMID)"
#   export INSTALLER_SIGN_IDENTITY="Developer ID Installer: Name (TEAMID)"
#   export NOTARY_PROFILE="<notarytool keychain profile>"
#   export REQUIRE_SIGNING=1
set -euo pipefail
cd "$(dirname "$0")/.."

# Fail fast on missing or partial signing/notarization configuration.
has_app_id=0
has_inst_id=0
has_notary=0
[ -n "${CODESIGN_IDENTITY:-}" ] && has_app_id=1
[ -n "${INSTALLER_SIGN_IDENTITY:-}" ] && has_inst_id=1
[ -n "${NOTARY_PROFILE:-}" ] && has_notary=1
sign_count=$((has_app_id + has_inst_id + has_notary))

if [ "${REQUIRE_SIGNING:-0}" = "1" ] && [ "$sign_count" -ne 3 ]; then
  echo "ERROR: REQUIRE_SIGNING=1 requires CODESIGN_IDENTITY, INSTALLER_SIGN_IDENTITY, and NOTARY_PROFILE." >&2
  exit 1
fi
if [ "$sign_count" -ne 0 ] && [ "$sign_count" -ne 3 ]; then
  echo "ERROR: Partial signing configuration detected; set all 3 of CODESIGN_IDENTITY, INSTALLER_SIGN_IDENTITY, and NOTARY_PROFILE (or none for unsigned local builds)." >&2
  exit 1
fi

if [ -n "${PYTHON:-}" ]; then
  PY="$PYTHON"
elif command -v python3.12 >/dev/null 2>&1; then
  PY="python3.12"
else
  PY="python3"
fi

[ -d .venv-mac ] || "$PY" -m venv .venv-mac
source .venv-mac/bin/activate
pip install -r requirements.txt -r packaging/requirements-build.txt
export PYTHONPATH="$PWD"

APP_VERSION=$(python -c "from src.paths import APP_VERSION; print(APP_VERSION)")
ARCH=$(uname -m)
PKG_PATH="dist/Lets-Learn-$ARCH.pkg"

python packaging/prefetch_models.py
pyinstaller packaging/lets-learn.spec --noconfirm --distpath dist --workpath build/pyi

if [ "$has_app_id" -eq 1 ]; then
  codesign --deep --force --options runtime --timestamp --sign "$CODESIGN_IDENTITY" "dist/Lets Learn.app"
else
  # Ad-hoc signature only for non-release local/manual builds on Apple Silicon.
  codesign --deep --force --sign - "dist/Lets Learn.app"
fi

# Stage payload & scripts for the single-step .pkg installer.
rm -rf build/pkg
mkdir -p build/pkg/root/Applications build/pkg/scripts
ditto "dist/Lets Learn.app" "build/pkg/root/Applications/Lets Learn.app"
cp -R packaging/macos_pkg/scripts/* build/pkg/scripts/
chmod 755 build/pkg/scripts/postinstall

pkgbuild   --root build/pkg/root   --component-plist packaging/macos_pkg/component.plist   --scripts build/pkg/scripts   --identifier com.bavatini.letslearn   --version "$APP_VERSION"   --install-location /   build/pkg/Lets-Learn-component.pkg

sed -e "s/__APP_VERSION__/$APP_VERSION/g" -e "s/__ARCH__/$ARCH/g"   packaging/macos_pkg/distribution.xml > build/pkg/distribution.xml

PRODUCTBUILD_ARGS=(
  --distribution build/pkg/distribution.xml
  --resources packaging/macos_pkg/resources
  --package-path build/pkg
)
if [ "$has_inst_id" -eq 1 ]; then
  PRODUCTBUILD_ARGS+=(--sign "$INSTALLER_SIGN_IDENTITY")
fi
mkdir -p dist
rm -f "$PKG_PATH"
productbuild "${PRODUCTBUILD_ARGS[@]}" "$PKG_PATH"

if [ "$sign_count" -eq 3 ]; then
  xcrun notarytool submit "$PKG_PATH" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$PKG_PATH"
fi

if [ ! -s "$PKG_PATH" ]; then
  echo "ERROR: Expected macOS installer $PKG_PATH was not produced or is empty." >&2
  exit 1
fi

echo "Done: $PKG_PATH"
