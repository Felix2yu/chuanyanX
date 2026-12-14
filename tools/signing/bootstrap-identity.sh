#!/usr/bin/env bash
#
# 传言客户端 · 创建（或复用）一个固定的本地代码签名身份
#
# 背景：build-app.sh 原来用 ad-hoc 签名（codesign -s -）。ad-hoc 签名没有身份，
# designated requirement 退化成 `cdhash H"…"`，每次构建的二进制一变它就变，
# 钥匙串 ACL 认不出"还是同一个应用"，于是每次重装都要重新授权一次。
#
# 这个脚本生成一张自签名代码签名证书（extendedKeyUsage=codeSigning），放进独立的
# 钥匙串，供 build-app.sh 用 `codesign --sign "ChuanyanX Local Signing"` 签名。
# 签出来的 DR 是：
#   designated => identifier "im.yufei.chuanyan" and certificate root = H"<证书指纹>"
# 只含证书指纹，与二进制内容无关，所以跨构建、跨重装都稳定。
#
# 证书**不需要**被系统信任：实测 codesign --verify --deep --strict 与
# spctl -a 都能通过，钥匙串也只比对 DR，不做信任链评估。
#
# 用法：
#   tools/signing/bootstrap-identity.sh            # 幂等：已存在就直接复用
#   tools/signing/bootstrap-identity.sh --force    # 删掉重建（DR 会变，钥匙串要重新授权一次）
#   tools/signing/bootstrap-identity.sh --status   # 只打印当前身份状态
#
# 环境变量：
#   CHUANYANX_SIGN_IDENTITY   身份名（默认 "ChuanyanX Local Signing"）
#   CHUANYANX_SIGN_KEYCHAIN   独立钥匙串路径（默认 ~/Library/Keychains/chuanyanx-signing.keychain-db）
#   CHUANYANX_SIGN_STATE      密码/证书存放目录（默认 ~/.local/state/chuanyanx）
#   CHUANYANX_SIGN_DAYS       证书有效期天数（默认 3650）
#
set -euo pipefail

IDENTITY="${CHUANYANX_SIGN_IDENTITY:-ChuanyanX Local Signing}"
KEYCHAIN="${CHUANYANX_SIGN_KEYCHAIN:-$HOME/Library/Keychains/chuanyanx-signing.keychain-db}"
STATE_DIR="${CHUANYANX_SIGN_STATE:-$HOME/.local/state/chuanyanx}"
PASS_FILE="$STATE_DIR/signing-keychain.pass"
CERT_FILE="$STATE_DIR/chuanyanx-signing.cer"
DAYS="${CHUANYANX_SIGN_DAYS:-3650}"

log()  { printf '\033[0;34m==>\033[0m %s\n' "$*"; }
ok()   { printf '\033[0;32m[OK]\033[0m %s\n' "$*"; }
warn() { printf '\033[0;33m[!]\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[0;31m[x]\033[0m %s\n' "$*" >&2; exit 1; }

MODE=ensure
case "${1:-}" in
    --force)   MODE=force ;;
    --status)  MODE=status ;;
    -h|--help)
        sed -n '3,30p' "$0" | sed 's/^# \{0,1\}//'
        exit 0
        ;;
    "") : ;;
    *) die "未知参数: $1（可用：--force / --status / --help）" ;;
esac

[ "$(uname -s)" = "Darwin" ] || die "此脚本仅支持 macOS"

# `security find-identity` 不加 -v：-v 只列"证书链可验证"的身份，自签名一律
# 被过滤掉（CSSMERR_TP_NOT_TRUSTED），但 signing 本身完全可用。
identity_present() {
    security find-identity -p codesigning "$KEYCHAIN" 2>/dev/null \
        | grep -qF "\"$IDENTITY\""
}

print_summary() {
    cat <<EOF

  身份名称   $IDENTITY
  独立钥匙串 $KEYCHAIN
  钥匙串密码 $PASS_FILE
  证书(可选) $CERT_FILE

构建时 build-app.sh 会自动使用这个身份；需要手工签名时：

  security unlock-keychain -p "\$(cat '$PASS_FILE')" "$KEYCHAIN"
  codesign --force --deep --sign "$IDENTITY" --keychain "$KEYCHAIN" 某个.app

EOF
}

# ---------------------------------------------------------------- --status
if [ "$MODE" = status ]; then
    if identity_present; then
        ok "固定签名身份已就绪：$IDENTITY"
        security find-identity -p codesigning "$KEYCHAIN"
        print_summary
    else
        warn "尚未创建固定签名身份（当前构建会回退到 ad-hoc）"
        exit 1
    fi
    exit 0
fi

# ------------------------------------------------------- 复用已有身份
if [ "$MODE" = ensure ] && identity_present; then
    [ -r "$PASS_FILE" ] || die "身份存在但密码文件丢失：$PASS_FILE（用 --force 重建）"
    security unlock-keychain -p "$(cat "$PASS_FILE")" "$KEYCHAIN" >/dev/null 2>&1 || true
    # 重装/迁移后分片列表可能丢失，补一次；失败不致命，签名时最多弹一次授权框。
    security set-key-partition-list -S apple-tool:,apple:,codesign: -s \
        -k "$(cat "$PASS_FILE")" "$KEYCHAIN" >/dev/null 2>&1 \
        || warn "私钥分片列表设置失败，签名时可能弹一次授权框"
    ok "固定签名身份已存在，直接复用：$IDENTITY"
    print_summary
    exit 0
fi

# ------------------------------------------------------------ 前置检查
command -v openssl >/dev/null 2>&1 || die "找不到 openssl（macOS 自带，检查 PATH）"
command -v security >/dev/null 2>&1 || die "找不到 security 命令"

# 身份名会写进 openssl 的配置，避免把分隔符带进去。
case "$IDENTITY" in
    *[=\[\]\"\\]*) die "身份名里不能包含 = [ ] \" \\ ：$IDENTITY" ;;
esac

mkdir -p "$STATE_DIR"
chmod 700 "$STATE_DIR"

# 密码：一次生成后复用。它只保护这个独立钥匙串里的这一把私钥，
# 不涉及用户登录密码；丢了就用 --force 重建（代价是重新授权一次）。
if [ -s "$PASS_FILE" ]; then
    KEYCHAIN_PASSWORD="$(cat "$PASS_FILE")"
else
    KEYCHAIN_PASSWORD="$(openssl rand -hex 32)"
    (umask 077; printf '%s' "$KEYCHAIN_PASSWORD" > "$PASS_FILE")
fi
chmod 600 "$PASS_FILE"

# ------------------------------------------------------------ 生成证书
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

cat > "$TMP/openssl.cnf" <<CNF
[ req ]
distinguished_name = dn
prompt             = no
default_md         = sha256

[ dn ]
CN = ${IDENTITY}
O  = ChuanyanX Local

[ codesign ]
basicConstraints     = critical, CA:FALSE
keyUsage             = critical, digitalSignature
extendedKeyUsage     = critical, codeSigning
subjectKeyIdentifier = hash
CNF

log "生成自签名代码签名证书（有效期 ${DAYS} 天）"
openssl req -x509 -newkey rsa:2048 -nodes -sha256 -days "$DAYS" \
    -config "$TMP/openssl.cnf" -extensions codesign \
    -keyout "$TMP/key.pem" -out "$TMP/cert.pem" >/dev/null 2>&1 \
    || die "openssl 生成证书失败"

# OpenSSL 3/4 默认用 AES-256 + PBKDF2 导出 PKCS#12，macOS 的 security 会报
# "MAC verification failed during PKCS12 import"。强制回落到 SHA1 MAC + 3DES。
P12_OK=0
if openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" \
        -out "$TMP/id.p12" -name "$IDENTITY" -passout "pass:$KEYCHAIN_PASSWORD" \
        -macalg sha1 -certpbe PBE-SHA1-3DES -keypbe PBE-SHA1-3DES 2>/dev/null; then
    P12_OK=1
elif openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" \
        -out "$TMP/id.p12" -name "$IDENTITY" -passout "pass:$KEYCHAIN_PASSWORD" 2>/dev/null; then
    # LibreSSL 等不认上面的参数，退回默认算法。
    P12_OK=1
fi
[ "$P12_OK" -eq 1 ] || die "导出 PKCS#12 失败"

# --------------------------------------------------------- 建独立钥匙串
# 不写进用户的 login 钥匙串，也不改全局搜索列表：build-app.sh 用 --keychain
# 显式指定，副作用只落在这一个文件上，卸载时删掉即可。
if [ -f "$KEYCHAIN" ]; then
    log "删除旧钥匙串：$KEYCHAIN"
    security delete-keychain "$KEYCHAIN" 2>/dev/null || rm -f "$KEYCHAIN"
fi

log "创建独立钥匙串"
security create-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN" >/dev/null
security set-keychain-settings -lut 21600 "$KEYCHAIN"
security unlock-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN" >/dev/null

log "导入签名身份"
IMPORT_OUT="$(security import "$TMP/id.p12" -k "$KEYCHAIN" -P "$KEYCHAIN_PASSWORD" \
    -T /usr/bin/codesign -T /usr/bin/security 2>&1)" \
    || die "导入 PKCS#12 失败：$IMPORT_OUT"

# 允许 codesign/security 无提示使用私钥；缺了这步每次签名都会弹授权框。
security set-key-partition-list -S apple-tool:,apple:,codesign: -s \
    -k "$KEYCHAIN_PASSWORD" "$KEYCHAIN" >/dev/null 2>&1 \
    || warn "私钥分片列表设置失败，签名时可能弹一次授权框"

# 导出 DER 证书，仅用于手工"信任"（可选，见 docs/signing.md）
openssl x509 -in "$TMP/cert.pem" -outform der -out "$CERT_FILE" 2>/dev/null || true
[ -f "$CERT_FILE" ] && chmod 644 "$CERT_FILE"

# ------------------------------------------------------------ 收尾校验
identity_present || die "身份创建后仍查不到，检查 $KEYCHAIN"

FINGERPRINT="$(openssl x509 -in "$TMP/cert.pem" -noout -fingerprint -sha256 2>/dev/null | cut -d= -f2)"
ok "固定签名身份已创建"
printf '  SHA-256   %s\n' "$FINGERPRINT"
print_summary
cat <<EOF
下一步：
  ./build-app.sh && ./install.sh .build/release/传言.app

首次运行新签名的应用，钥匙串里已有的旧令牌项记录的还是 ad-hoc 签名的指纹，
会再弹一次授权——点「始终允许」，此后跨构建、跨重装都不再询问。

EOF
