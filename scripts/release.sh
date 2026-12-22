#!/bin/zsh
# build/HIDra.zip 을 만들고, 앱에 이 Mac의 개인정보가 들어 있지 않은지 검사한다. 버전은 Resources/Info.plist 에서 읽는다.
# --publish <설명 파일>: 이미 만들어 점검한 zip을 그대로 깃허브 릴리스로 올린다. 커밋과 푸시가 끝나 있어야 한다.
set -euo pipefail
cd "${0:A:h}/.."
VERSION=$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)
APP=build/HIDra.app ZIP=build/HIDra.zip

if [[ "${1:-}" == "--publish" ]]; then
    git fetch -q
    [[ -z "$(git status --porcelain)" && "$(git rev-parse HEAD)" == "$(git rev-parse origin/main)" ]] || { echo "중단: 커밋이나 푸시가 안 된 변경이 있습니다"; exit 1; }
    [[ "$(plutil -extract HIDraCommit raw "$APP/Contents/Info.plist")" == "$(git rev-parse --short HEAD)" ]] || { echo "중단: zip이 지금 커밋으로 만든 것이 아닙니다"; exit 1; }
    gh release create "v$VERSION" "$ZIP" --target "$(git rev-parse HEAD)" --title "HIDra $VERSION" --notes-file "${2:?릴리스 설명 파일}"
    exit
fi

scripts/build.sh --universal

# 이미 설치된 HIDra는 같은 인증서로 서명된 업데이트만 받아들인다. 다른 인증서로 올리면 모두 업데이트가 막힌다.
[[ "$(codesign -d -r- "$APP" 2>/dev/null)" == *97eb1cfbc633b58df942f7e5566d0e619df5ed8b* ]] || { echo "중단: 지금까지의 릴리스와 서명 인증서가 다릅니다"; exit 1; }

hardware=$(ioreg -rd1 -c IOPlatformExpertDevice)
for word in "$USER" "$HOME" "$(id -F)" "$(scutil --get ComputerName)" \
            "$(sed -n 's/.*"IOPlatformSerialNumber" = "\(.*\)"/\1/p' <<<"$hardware")" "$(sed -n 's/.*"IOPlatformUUID" = "\(.*\)"/\1/p' <<<"$hardware")"; do
    [[ -n "$word" ]] || continue
    if grep -rqaiF -- "$word" "$APP"; then echo "중단: 앱에 개인정보가 들어 있습니다"; exit 1; fi
done
rm -f "$ZIP"; ditto -c -k --keepParent --norsrc --noextattr "$APP" "$ZIP"
echo "완료: $ZIP ($VERSION, $(lipo -archs "$APP/Contents/MacOS/HIDra"))"
shasum -a 256 "$ZIP"
