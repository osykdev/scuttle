#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="Scuttle"
VERSION="${VERSION:-$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "${ROOT_DIR}/Resources/Info.plist")}"
UNIVERSAL=false

if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "Expected a version like 0.1.0" >&2
  exit 1
fi

for arg in "$@"; do
  case "$arg" in
    --universal) UNIVERSAL=true ;;
    *) echo "Unknown option: $arg" >&2; exit 1 ;;
  esac
done

DIST_DIR="${ROOT_DIR}/dist"
APP_BUNDLE="${DIST_DIR}/${APP_NAME}.app"
CONTENTS_DIR="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"

echo "==> Building ${APP_NAME} (universal=${UNIVERSAL})..."
BUILD_ARGS=(-c release --package-path "${ROOT_DIR}")
if [[ "${UNIVERSAL}" == "true" ]]; then
  BUILD_ARGS+=(--arch arm64 --arch x86_64)
fi
swift build "${BUILD_ARGS[@]}"
BIN_PATH="$(swift build "${BUILD_ARGS[@]}" --show-bin-path)/${APP_NAME}"
if [[ "${UNIVERSAL}" == "true" ]]; then
  lipo "${BIN_PATH}" -verify_arch arm64
  lipo "${BIN_PATH}" -verify_arch x86_64
fi

rm -rf "${APP_BUNDLE}"
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"
cp "${BIN_PATH}" "${MACOS_DIR}/${APP_NAME}"
chmod +x "${MACOS_DIR}/${APP_NAME}"

cp "${ROOT_DIR}/Resources/Info.plist" "${CONTENTS_DIR}/Info.plist"
cp "${ROOT_DIR}/LICENSE" "${RESOURCES_DIR}/LICENSE.txt"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${VERSION}" "${CONTENTS_DIR}/Info.plist"

echo "==> Generating AppIcon.icns..."
ICONSET_DIR="${DIST_DIR}/AppIcon.iconset"
rm -rf "${ICONSET_DIR}"
swift "${ROOT_DIR}/scripts/generate-icon.swift" "${ICONSET_DIR}"
iconutil -c icns "${ICONSET_DIR}" -o "${RESOURCES_DIR}/AppIcon.icns"
rm -rf "${ICONSET_DIR}"

echo "==> Signing ${APP_BUNDLE}..."
if [[ -n "${CODESIGN_IDENTITY:-}" ]]; then
  codesign --force --options runtime --timestamp --sign "${CODESIGN_IDENTITY}" "${APP_BUNDLE}"
else
  codesign --force --deep --sign - "${APP_BUNDLE}"
fi
codesign --verify --deep --strict "${APP_BUNDLE}"

ZIP_PATH="${DIST_DIR}/${APP_NAME}-${VERSION}.zip"
rm -f "${ZIP_PATH}"
ditto -c -k --sequesterRsrc --keepParent "${APP_BUNDLE}" "${ZIP_PATH}"
unzip -p "${ZIP_PATH}" "${APP_NAME}.app/Contents/Resources/LICENSE.txt" | cmp "${ROOT_DIR}/LICENSE" -

cd "${DIST_DIR}"
shasum -a 256 "${ZIP_PATH##*/}" > "${ZIP_PATH}.sha256"
read -r SHA256 _ < "${ZIP_PATH}.sha256"
if [[ "${UNIVERSAL}" == "true" ]]; then
  sed -e "s/@VERSION@/${VERSION}/" -e "s/@SHA256@/${SHA256}/" \
    "${ROOT_DIR}/Casks/scuttle.rb.in" > scuttle.rb
  ruby -c scuttle.rb
fi
echo "==> Packaged: ${APP_BUNDLE}"
echo "==> Archive:  ${ZIP_PATH}"
echo "==> SHA256:   ${SHA256}"
