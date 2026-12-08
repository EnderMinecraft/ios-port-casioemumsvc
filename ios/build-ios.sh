#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="${ROOT_DIR}/build-ios"
OUT_DIR="${BUILD_DIR}/ipa-out"
IPA_NAME="nX-U8EmuiOS.ipa"

CMAKE_ARGS=(
    -S "${ROOT_DIR}"
    -B "${BUILD_DIR}"
    -G Ninja
    -DCMAKE_BUILD_TYPE=Release
    -DCMAKE_SYSTEM_NAME=iOS
    -DCMAKE_OSX_SYSROOT=iphoneos
    -DCMAKE_OSX_ARCHITECTURES=arm64
    -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0
    -DBUILD_EXECUTABLE=ON
    -DBUILD_MCP_PLUGIN=OFF
    -DBUILD_LIBCURL_DOCS=OFF
    -DBUILD_MISC_DOCS=OFF
    -DENABLE_CURL_MANUAL=OFF
)

if command -v ccache >/dev/null 2>&1; then
    CMAKE_ARGS+=(
        -DCMAKE_C_COMPILER_LAUNCHER=ccache
        -DCMAKE_CXX_COMPILER_LAUNCHER=ccache
    )
fi

echo "[iOS Build] Configuring CMake (Ninja) for iOS 14.0+ (arm64)..."
cmake "${CMAKE_ARGS[@]}"

echo "[iOS Build] Building nX-U8EmuiOS (Release, iphoneos)..."
cmake --build "${BUILD_DIR}" --parallel

APP_PATH="${BUILD_DIR}/CasioEmuMsvc/CasioEmuMsvc.app"
if [ ! -d "${APP_PATH}" ]; then
    APP_PATH="$(find "${BUILD_DIR}" -maxdepth 4 -type d -name "CasioEmuMsvc.app" | head -n 1)"
fi
if [ -z "${APP_PATH}" ] || [ ! -d "${APP_PATH}" ]; then
    echo "[iOS Build] ERROR: CasioEmuMsvc.app not found!"
    exit 1
fi

if [ ! -f "${APP_PATH}/CasioEmuMsvc" ]; then
    echo "[iOS Build] ERROR: CasioEmuMsvc binary missing in ${APP_PATH}!"
    exit 1
fi

echo "[iOS Build] Bundling locales, icons, and roms.db..."
if [ -d "${ROOT_DIR}/ios/icons" ]; then
    cp -f "${ROOT_DIR}/ios/icons/"*.png "${APP_PATH}/" || true
fi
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
cp -R "${APP_PATH}" "${OUT_DIR}/Payload/nX-U8EmuiOS.app"
(cd "${OUT_DIR}" && zip -qr "${BUILD_DIR}/${IPA_NAME}" Payload)

echo "[iOS Build] Done: ${BUILD_DIR}/${IPA_NAME}"
