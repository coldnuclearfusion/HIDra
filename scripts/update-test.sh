#!/bin/zsh
# build/HIDra.app 을 설치한 뒤, 가짜 릴리스로 업데이트를 끝까지 해 본다. 서명이 다르거나 손상된 앱은 거부해야 한다.
# 끝나면 build/HIDra.app 으로 되돌린다. 약 30초. 서명 인증서(make-cert.sh)가 있어야 한다.
set -euo pipefail
cd "${0:A:h}/.."
BUILT="$PWD/build/HIDra.app" APP=/Applications/HIDra.app NEW=99.0
CURRENT=$(plutil -extract CFBundleShortVersionString raw "$BUILT/Contents/Info.plist")
DIR=$(mktemp -d) RESULT="$HOME/Library/Logs/HIDra/integration-test.txt"
install() {
    pkill -TERM -x HIDra 2>/dev/null && sleep 1.5 || true
    rm -rf "$APP"; ditto "$BUILT" "$APP"
}
cleanup() { install; open "$APP"; rm -rf "$DIR"; }
trap cleanup EXIT

# <이름> <앱에 적을 버전> <서명> [서명 뒤에 할 일]
fake() {
    local app="$DIR/$1/HIDra.app"
    mkdir -p "$DIR/$1"; ditto "$BUILT" "$app"
    plutil -replace CFBundleShortVersionString -string "$2" "$app/Contents/Info.plist"
    codesign --force --options runtime --sign "$3" "$app" 2>/dev/null
    [[ -z "${4:-}" ]] || echo x >> "$app/Contents/Resources/AppIcon.icns"
    ditto -c -k --keepParent --norsrc --noextattr "$app" "$DIR/$1.zip"
    rm -rf "$DIR/$1" # 같은 식별자의 앱이 여럿 남으면 macOS가 엉뚱한 것을 열 수 있다
}
release() { echo "{\"tag_name\":\"v$2\",\"assets\":[{\"name\":\"HIDra.zip\",\"browser_download_url\":\"file://$DIR/$1.zip\"}]}" > "$DIR/$1.json"; }
fake good $NEW "HIDra Local Signing"
fake adhoc $NEW -
fake tampered $NEW "HIDra Local Signing" yes
fake old 0.0.1 "HIDra Local Signing"
head -c 100000 /dev/urandom > "$DIR/broken.zip"
for name in good adhoc tampered old broken missing; do release $name $NEW; done
release same "$CURRENT"

install; rm -f "$RESULT"
open "$APP" --args --integration-test "$RESULT" "$DIR/keys.log" --update "$DIR"
for i in {1..50}; do sleep 1; grep -q '^DONE' "$RESULT" 2>/dev/null && break; [[ "$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist" 2>/dev/null)" == $NEW ]] && break; done
sleep 4
cat "$RESULT"
ok=1
expect() { if eval "$2"; then echo "PASS $1"; else echo "FAIL $1"; ok=0; fi; }
expect "새 버전으로 교체" '[[ "$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")" == $NEW ]]'
expect "교체한 앱의 서명 정상" 'codesign --verify --strict "$APP"'
expect "하나만 다시 실행됨" '[[ $(pgrep -x HIDra | wc -l) -eq 1 && "$(ps -o args= -p "$(pgrep -x HIDra | head -1)")" == "$APP"/*--settings* ]]'
expect "권한 유지" 'tail -5 "$HOME/Library/Logs/HIDra/hidra.log" | grep -q "이벤트 탭 시작"'
[[ $ok == 1 ]] && ! grep -q '^FAIL' "$RESULT"
