#!/bin/zsh
# Builds build/Colorcast.app. Signs with your Apple Development certificate so
# Bluetooth and Screen Recording permissions survive rebuilds.
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release

APP="build/Colorcast.app"
# Assembled under another name and moved into place only once signed, so a failed step never
# leaves an unsigned app behind: launching one makes macOS tie permissions to the wrong signature.
STAGE="build/Colorcast.partial.app"
rm -rf "$STAGE"
mkdir -p "$STAGE/Contents/MacOS" "$STAGE/Contents/Resources"
cp .build/release/Colorcast "$STAGE/Contents/MacOS/Colorcast"
cp Resources/Info.plist "$STAGE/Contents/Info.plist"

# The app icon: compiles the layered Icon Composer file into Assets.car (with Liquid Glass)
# and AppIcon.icns (for older macOS). actool needs absolute paths.
xcrun actool "$PWD/Resources/AppIcon.icon" --compile "$PWD/$STAGE/Contents/Resources" \
    --platform macosx --minimum-deployment-target 15.0 --app-icon AppIcon \
    --output-partial-info-plist "$PWD/build/icon-info.plist" --errors > /dev/null

IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/ { print $2; exit }')}"
codesign --force --sign "${IDENTITY:--}" "$STAGE"
rm -rf "$APP"
mv "$STAGE" "$APP"
echo "Built $APP (signed with ${IDENTITY:-ad-hoc})"
