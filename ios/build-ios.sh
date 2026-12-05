#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="${ROOT_DIR}/build-ios"
OUT_DIR="${BUILD_DIR}/ipa-out"
IPA_NAME="CasioEmuMsvc-iOS16-TrollStore-LiveContainer.ipa"

LAUNCHER_ARGS=()
if command -v ccache >/dev/null 2>&1; then
    echo "[iOS Build] ccache enabled"
    LAUNCHER_ARGS=(-DCMAKE_C_COMPILER_LAUNCHER=ccache -DCMAKE_CXX_COMPILER_LAUNCHER=ccache -DCMAKE_OBJC_COMPILER_LAUNCHER=ccache -DCMAKE_OBJCXX_COMPILER_LAUNCHER=ccache)
fi

# Ninja + ccache is much faster than the Xcode generator. Falls back to Xcode if Ninja is missing.
if command -v ninja >/dev/null 2>&1; then
    GENERATOR_ARGS=(-G Ninja -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_SYSROOT=iphoneos)
else
    GENERATOR_ARGS=(-G Xcode -DCMAKE_XCODE_ATTRIBUTE_CODE_SIGNING_ALLOWED=NO -DCMAKE_XCODE_ATTRIBUTE_CODE_SIGNING_REQUIRED=NO -DCMAKE_XCODE_ATTRIBUTE_CODE_SIGN_IDENTITY="")
fi

echo "[iOS Build] Configuring CMake for iOS 16.0+ (arm64)..."
cmake -S "${ROOT_DIR}" -B "${BUILD_DIR}" "${GENERATOR_ARGS[@]}" "${LAUNCHER_ARGS[@]}" \
    -DCMAKE_SYSTEM_NAME=iOS \
    -DCMAKE_OSX_ARCHITECTURES=arm64 \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=16.0 \
    -DBUILD_EXECUTABLE=ON \
    -DBUILD_MCP_PLUGIN=OFF

echo "[iOS Build] Building CasioEmuMsvc (Release, iphoneos)..."
# Only build the app target (skips curl docs/man targets, ALL_BUILD, etc.)
cmake --build "${BUILD_DIR}" --config Release --target CasioEmuMsvc --parallel "$(sysctl -n hw.ncpu)"

APP_PATH="$(find "${BUILD_DIR}" -maxdepth 4 -type d -name "CasioEmuMsvc.app" | head -n 1)"
if command -v ccache >/dev/null 2>&1; then ccache -s || true; fi
if [ -z "${APP_PATH}" ] || [ ! -d "${APP_PATH}" ]; then
    echo "[iOS Build] ERROR: CasioEmuMsvc.app not found!"
    exit 1
fi

echo "[iOS Build] Bundling locales and roms.db..."
mkdir -p "${APP_PATH}/locales"
cp -f "${ROOT_DIR}/CasioEmuMsvc/locales/"*.lc "${APP_PATH}/locales/" || true
if [ -f "${ROOT_DIR}/CasioEmuMsvc/roms.db" ]; then
    cp -f "${ROOT_DIR}/CasioEmuMsvc/roms.db" "${APP_PATH}/roms.db"
fi

echo "[iOS Build] Signing app bundle for TrollStore / LiveContainer..."
if command -v ldid >/dev/null 2>&1; then
    ldid -S"${ROOT_DIR}/ios/entitlements.plist" "${APP_PATH}/CasioEmuMsvc"
else
    codesign --force --deep --sign - --entitlements "${ROOT_DIR}/ios/entitlements.plist" "${APP_PATH}" || true
fi

echo "[iOS Build] Packaging ${IPA_NAME}..."
rm -rf "${OUT_DIR}"
mkdir -p "${OUT_DIR}/Payload"
cp -R "${APP_PATH}" "${OUT_DIR}/Payload/CasioEmuMsvc.app"
(cd "${OUT_DIR}" && zip -qr "${BUILD_DIR}/${IPA_NAME}" Payload)

echo "[iOS Build] Done: ${BUILD_DIR}/${IPA_NAME}"
