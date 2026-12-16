#!/bin/bash
# Build Kienplayer từ source (macOS + Xcode).
#
#   ./build.sh                 -> build cho simulator (kiểm tra biên dịch)
#   ./build.sh device          -> build cho máy thật (cần đã set DEVELOPMENT_TEAM)
#   ./build.sh archive         -> tạo .xcarchive + xuất .ipa (cần export options)
#
# Cần: Xcode 15+, và mở Xcode một lần để đồng ý license.

set -euo pipefail
cd "$(dirname "$0")"

SCHEME="Kienplayer"
PROJECT="Kienplayer.xcodeproj"
MODE="${1:-simulator}"

if ! command -v xcodebuild >/dev/null 2>&1; then
  echo "Không tìm thấy xcodebuild. Script này phải chạy trên macOS có Xcode."
  exit 1
fi

case "$MODE" in
  simulator)
    echo "==> Build cho iOS Simulator"
    xcodebuild \
      -project "$PROJECT" \
      -scheme "$SCHEME" \
      -configuration Debug \
      -sdk iphonesimulator \
      -destination 'generic/platform=iOS Simulator' \
      CODE_SIGNING_ALLOWED=NO \
      build
    ;;
  device)
    echo "==> Build cho máy thật (Debug)"
    if ! security find-identity -v -p codesigning | grep -q "Apple Development"; then
      echo "Chưa có signing identity. Mở Xcode > Settings > Accounts để thêm Apple ID."
      exit 1
    fi
    xcodebuild \
      -project "$PROJECT" \
      -scheme "$SCHEME" \
      -configuration Debug \
      -destination 'generic/platform=iOS' \
      build
    ;;
  archive)
    echo "==> Archive bản Release"
    xcodebuild \
      -project "$PROJECT" \
      -scheme "$SCHEME" \
      -configuration Release \
      -destination 'generic/platform=iOS' \
      -archivePath build/Kienplayer.xcarchive \
      archive

    echo "Đã có: build/Kienplayer.xcarchive"
    echo "Xuất IPA: làm tiếp bằng Xcode (Window > Organizer > Distribute App)"
    echo "hoặc: xcodebuild -exportArchive -archivePath build/Kienplayer.xcarchive \\"
    echo "        -exportOptionsPlist ExportOptions.plist -exportPath build/ipa"
    ;;
  *)
    echo "Cách dùng: ./build.sh [simulator|device|archive]"
    exit 1
    ;;
esac
