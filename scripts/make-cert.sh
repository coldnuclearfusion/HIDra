#!/bin/zsh
# 이 Mac에서만 쓰는 코드 서명 인증서를 로그인 키체인에 만든다. 한 번만 실행하면 된다.
# macOS는 "같은 인증서로 서명된 앱"에 권한을 묶으므로, 다시 빌드해도 손쉬운 사용 권한이 유지된다.
# 되돌리기: 키체인 접근 앱에서 "HIDra Local Signing" 인증서와 키를 삭제.
set -euo pipefail
IDENTITY="HIDra Local Signing"
if security find-certificate -c "$IDENTITY" >/dev/null 2>&1; then echo "이미 있습니다: $IDENTITY"; exit 0; fi

DIR=$(mktemp -d); trap 'rm -rf "$DIR"' EXIT
PASS=$(/usr/bin/openssl rand -hex 16)
cat > "$DIR/c.cnf" <<CNF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $IDENTITY
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CNF
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$DIR/c.cnf" -keyout "$DIR/k.pem" -out "$DIR/c.pem" 2>/dev/null
/usr/bin/openssl pkcs12 -export -inkey "$DIR/k.pem" -in "$DIR/c.pem" -name "$IDENTITY" -out "$DIR/c.p12" -passout "pass:$PASS"
# 개인 키는 codesign만 쓸 수 있게 한다.
security import "$DIR/c.p12" -k "$HOME/Library/Keychains/login.keychain-db" -P "$PASS" -T /usr/bin/codesign
echo "생성 완료. 첫 서명 때 키체인 접근을 묻는 창이 뜨면 '항상 허용'을 누르세요."
