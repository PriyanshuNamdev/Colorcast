#!/bin/zsh
# Builds build/Colorcast.app. Signs with your Apple Development certificate so
# Bluetooth and Screen Recording permissions survive rebuilds.
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release

APP="build/Colorcast.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/Colorcast "$APP/Contents/MacOS/Colorcast"
cp Resources/Info.plist "$APP/Contents/Info.plist"

IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/ { print $2; exit }')}"
codesign --force --sign "${IDENTITY:--}" "$APP"
echo "Built $APP (signed with ${IDENTITY:-ad-hoc})"
