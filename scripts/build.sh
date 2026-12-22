#!/bin/zsh
# build/HIDra.app 을 만든다.  --install 을 붙이면 /Applications 에 설치하고 다시 실행한다.
# --universal: 애플 실리콘과 인텔을 모두 지원하는 배포용 (Xcode 필요).
set -euo pipefail
cd "${0:A:h}/.."
IDENTITY="HIDra Local Signing"
APP=build/HIDra.app

ARCHS=(); [[ "${1:-}" == "--universal" ]] && ARCHS=(--arch arm64 --arch x86_64)
swift build -c release $ARCHS
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$(swift build -c release $ARCHS --show-bin-path)/HIDra" "$APP/Contents/MacOS/HIDra"
# 디버그 정보에는 빌드한 폴더의 경로(사용자 이름 포함)가 들어 있다. 함수 이름은 남겨 두어 문제를 추적할 수 있게 한다.
strip -S "$APP/Contents/MacOS/HIDra"
cp Resources/Info.plist "$APP/Contents/Info.plist"
# 새 형식(.icon)은 다크·투명 모드를 지원하지만 Xcode가 있어야 만들 수 있다. 없으면 icns만으로도 아이콘은 나온다.
if xcrun --find actool >/dev/null 2>&1; then
    xcrun actool "$PWD/Resources/AppIcon.icon" --compile "$PWD/$APP/Contents/Resources" --app-icon AppIcon --platform macosx \
        --minimum-deployment-target 15.0 --output-partial-info-plist "$PWD/build/icon.plist" --errors --warnings >build/actool.log \
        || { cat build/actool.log; exit 1; }
fi
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
plutil -insert HIDraCommit -string "$(git rev-parse --short HEAD 2>/dev/null || echo dev)" "$APP/Contents/Info.plist"

if security find-certificate -c "$IDENTITY" >/dev/null 2>&1; then
    codesign --force --options runtime --sign "$IDENTITY" "$APP"
else
    codesign --force --options runtime --sign - "$APP"
    echo "주의: 임시 서명입니다. 다시 빌드할 때마다 손쉬운 사용 권한을 새로 줘야 합니다. scripts/make-cert.sh 를 한 번 실행하면 해결됩니다."
fi
codesign --verify --strict "$APP"
echo "완료: $PWD/$APP"

if [[ "${1:-}" == "--install" ]]; then
    # SIGTERM을 받으면 HIDra가 키 매핑을 되돌리고 끝난다.
    pkill -TERM -x HIDra 2>/dev/null && sleep 1 || true
    rm -rf /Applications/HIDra.app
    ditto "$APP" /Applications/HIDra.app
    open /Applications/HIDra.app
    echo "설치: /Applications/HIDra.app"
fi
