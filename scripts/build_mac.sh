#!/bin/zsh
# Builds the app into dist/Toleh.app. Drag it from there into Applications.
set -eu
cd ${0:A:h}/..
built=${TOLEH_BUILD:-${TMPDIR:-/tmp}/toleh-public-build}
mkdir -p $built dist
xcodebuild build -project Toleh.xcodeproj -scheme Toleh -configuration Release -destination generic/platform=macOS \
  -derivedDataPath $built/dd-release COMPILER_INDEX_STORE_ENABLE=NO CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO > $built/release.log 2>&1 \
  || { grep -E "error:" $built/release.log; echo "It didn’t build. The whole log is in $built/release.log"; exit 1 }
app=$built/dd-release/Build/Products/Release/Toleh.app
codesign --verify --strict --deep $app
rm -rf dist/Toleh.app
mv $app dist/Toleh.app   # Moved, not copied. Otherwise Spotlight finds two of them.
echo "Made dist/Toleh.app ($(lipo -archs dist/Toleh.app/Contents/MacOS/Toleh))"
