#!/bin/bash
# 创建（幂等）本机自签名代码签名证书 "BarTools Self-Signed"
# 目的：让 BarTools 的 designated requirement 绑定证书而不是 cdhash，
#      这样每次重新编译（cdhash 变化）后，辅助功能等 TCC 授权不会失效。
# 只需要在一台机器上跑一次；重复跑会直接跳过。
set -euo pipefail

IDENTITY="BarTools Self-Signed"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"
P12PASS="bartools-local"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

if security find-certificate -c "$IDENTITY" -p "$KEYCHAIN" >/dev/null 2>&1; then
  echo "==> 已存在证书：$IDENTITY（跳过）"
  exit 0
fi

echo "==> 生成自签名证书（有效期 10 年）"
cat > "$WORK/cs.cnf" <<'CNF'
[req]
distinguished_name=dn
prompt=no
[dn]
CN=BarTools Self-Signed
O=BarTools
[ext]
keyUsage=critical,digitalSignature
extendedKeyUsage=critical,codeSigning
basicConstraints=critical,CA:false
CNF

openssl req -x509 -newkey rsa:2048 -nodes \
  -keyout "$WORK/key.pem" -out "$WORK/cert.pem" \
  -days 3650 -config "$WORK/cs.cnf" -subj "/CN=$IDENTITY/O=BarTools" 2>/dev/null

openssl pkcs12 -export -inkey "$WORK/key.pem" -in "$WORK/cert.pem" \
  -out "$WORK/bt.p12" -passout "pass:$P12PASS" -name "$IDENTITY" 2>/dev/null

echo "==> 导入登录钥匙串（预授权 codesign 访问私钥，后续签名不弹窗）"
security import "$WORK/bt.p12" -k "$KEYCHAIN" -P "$P12PASS" \
  -T /usr/bin/codesign -T /usr/bin/security >/dev/null

echo "==> 设为受信任（用户域根证书，用于消除 Gatekeeper 提示）"
security add-trusted-cert -r trustRoot -k "$KEYCHAIN" "$WORK/cert.pem" 2>/dev/null \
  || echo "    （信任设置被跳过：不影响本地签名与运行）"

echo "==> 完成，可用身份："
security find-certificate -c "$IDENTITY" -Z "$KEYCHAIN" | grep -E "SHA-1|altsubject" | head -2 || true
