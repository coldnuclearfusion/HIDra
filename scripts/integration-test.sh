#!/bin/zsh
# 설치된 HIDra를 점검 모드로 다시 띄워 창 전환·키보드·일시정지·알람을 실제 입력으로 확인한다. 약 1분, 그동안 키보드를 쓰지 말 것.
# --only-switch, --only-fullscreen, --only-input, --only-settings, --only-uninstall, --only-alarm: 일부만 점검. --stress-input: 한/영 전환 110회 반복.
# --discord "<창 제목>": 디스코드에서 한글을 보낸 직후의 한/영 전환. 메시지를 실제로 보내므로 혼자 쓰는 채널에서만.
# --measure-input: macOS 단축키 방식과 직접 전환 방식 비교.
# 닫기·종료·최소화는 시험용 앱의 창에만 보낸다.
set -euo pipefail
cd "${0:A:h}/.."
RESULT="$HOME/Library/Logs/HIDra/integration-test.txt"; rm -f "$RESULT"
DIR=$(mktemp -d)
# 시험용 앱이 이미 꺼져 있으면 pkill이 실패하므로, 거기서 멈추지 않고 끝까지 치우게 한다.
cleanup() {
    pkill -x HIDraProbe 2>/dev/null && sleep 0.5 || true
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$DIR/HIDraProbe.app" >/dev/null 2>&1 || true
    defaults delete local.hidra.probe 2>/dev/null || true
    rm -rf "$DIR" "$HOME/Library/Caches/local.hidra.probe" "$HOME/Library/WebKit/local.hidra.probe"
}
trap cleanup EXIT
APP="$DIR/HIDraProbe.app"
mkdir -p "$APP/Contents/MacOS"
swiftc -swift-version 5 Tests/Probe/main.swift -o "$APP/Contents/MacOS/HIDraProbe"
cat > "$APP/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.hidra.probe</string><key>CFBundleName</key><string>HIDraProbe</string>
<key>CFBundleExecutable</key><string>HIDraProbe</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>
P
codesign --force --sign - "$APP" 2>/dev/null
pkill -TERM -x HIDra 2>/dev/null && sleep 1.5 || true
open -n "$APP" --args "$DIR/keys.log"
open /Applications/HIDra.app --args --integration-test "$RESULT" "$DIR/keys.log" "$@"
for i in {1..90}; do sleep 1; grep -q '^DONE' "$RESULT" 2>/dev/null && break; done
pkill -TERM -x HIDra 2>/dev/null && sleep 1 || true; open /Applications/HIDra.app # 평소 모드로 되돌린다
cat "$RESULT" 2>/dev/null || echo "FAIL 결과 파일이 없습니다"
grep -q '^DONE' "$RESULT" && ! grep -q '^FAIL' "$RESULT"
