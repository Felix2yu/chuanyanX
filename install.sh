#!/bin/bash
# 传言 (chuanyanX) 本地一键安装
# 自动识别三种来源：源码仓库 / 现成 .app / 预构建 tar.gz
set -euo pipefail

APP_NAME="chuanyanX"          # 包内可执行文件名，保持 ASCII
APP_BUNDLE="传言.app"          # Finder / Dock / 通知设置显示的名字
INSTALL_DIR="${INSTALL_DIR:-/Applications}"
CLI_DIR="${CLI_DIR:-/usr/local/bin}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

log()  { printf '\033[0;34m==>\033[0m %s\n' "$*" >&2; }
ok()   { printf '\033[0;32m[OK]\033[0m %s\n' "$*"; }
warn() { printf '\033[0;33m[!]\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[0;31m[x]\033[0m %s\n' "$*" >&2; exit 1; }

usage() {
    cat <<'EOF'
用法: ./install.sh [来源] [选项]

来源（不传则自动探测，按优先级：源码 > .app > tar.gz）：
  源码目录    含 build-app.sh 与 Package.swift，先构建再安装
  xxx.app     直接使用现成的 app bundle
  xxx.tar.gz  解压后使用其中的 传言.app

选项:
  -n, --dry-run   只打印将要执行的操作，不做任何写入
  -h, --help      显示帮助

环境变量:
  INSTALL_DIR  安装目标目录（默认 /Applications）
  CLI_DIR      CLI 软链目录（默认 /usr/local/bin）

权限：优先直接写入；目录不可写时才尝试 sudo；无 sudo 时回退到
  ~/Applications 与 ~/.local/bin（后者需加入 PATH）。
EOF
}

DRY_RUN=0
SRC_ARG=""
for arg in "$@"; do
    case "$arg" in
        -h|--help) usage; exit 0 ;;
        -n|--dry-run) DRY_RUN=1 ;;
        -*) die "未知选项: $arg" ;;
        *)
            [ -z "$SRC_ARG" ] || die "只能指定一个来源参数"
            SRC_ARG="$arg"
            ;;
    esac
done

# dry-run 时只打印命令，不实际执行
run() {
    if [ "$DRY_RUN" -eq 1 ]; then
        printf '[dry-run]'; printf ' %q' "$@"; printf '\n'
    else
        "$@"
    fi
}

# 目录是否可直接写入：找到最近的存在祖先判断其写权限
dir_writable() {
    local p="$1"
    while [ ! -e "$p" ] && [ "$p" != "/" ]; do
        p="$(dirname "$p")"
    done
    [ -w "$p" ]
}

# sudo 是否可用（免密，非交互安全）
SUDO_OK=0
if [ "$DRY_RUN" -eq 0 ] && command -v sudo >/dev/null 2>&1 && sudo -n true 2>/dev/null; then
    SUDO_OK=1
fi

# 统一执行：目标目录可直接写则直接执行，否则在 sudo 可用时提权
# 用法：elevate <目标目录> <命令...>
elevate() {
    local dir="$1"; shift
    if dir_writable "$dir"; then
        run "$@"
    elif [ "$SUDO_OK" -eq 1 ]; then
        run sudo "$@"
    else
        die "既无法写入 ${dir}，也没有可用的 sudo 权限"
    fi
}

TMP_DIRS=()
cleanup() {
    if [ ${#TMP_DIRS[@]} -gt 0 ]; then
        for d in "${TMP_DIRS[@]}"; do
            [ -n "$d" ] && rm -rf -- "$d"
        done
    fi
}
trap cleanup EXIT

mktemp_dir() {
    local d
    d="$(mktemp -d)"
    TMP_DIRS+=("$d")
    printf '%s\n' "$d"
}

extract_app() {
    local archive="$1" tmp found
    tmp="$(mktemp_dir)"
    log "解压 $archive"
    tar -xzf "$archive" -C "$tmp"
    found="$(find "$tmp" -type d -name "$APP_BUNDLE" -print -quit)"
    [ -n "$found" ] || die "压缩包中未找到 $APP_BUNDLE"
    printf '%s\n' "$found"
}

build_from_source() {
    local src="$1"
    log "识别为源码仓库：$src"
    if [ "$DRY_RUN" -eq 1 ]; then
        printf '[dry-run] (cd %q && ./build-app.sh)\n' "$src" >&2
    else
        (cd "$src" && ./build-app.sh)
    fi
    printf '%s\n' "$src/.build/release/$APP_BUNDLE"
}

find_source() {
    local candidate="$SRC_ARG"
    if [ -n "$candidate" ]; then
        [ -e "$candidate" ] || die "来源不存在: $candidate"
        case "$candidate" in
            *.app)
                printf '%s\n' "$candidate"
                return
                ;;
            *.tar.gz|*.tgz)
                extract_app "$candidate"
                return
                ;;
            *)
                if [ -f "$candidate/build-app.sh" ] && [ -f "$candidate/Package.swift" ]; then
                    build_from_source "$candidate"
                    return
                fi
                die "无法识别的来源（需为 .app / .tar.gz / 源码目录）: $candidate"
                ;;
        esac
    fi

    local base tarball found
    for base in "$SCRIPT_DIR" "$PWD"; do
        if [ -f "$base/build-app.sh" ] && [ -f "$base/Package.swift" ]; then
            build_from_source "$base"
            return
        fi
    done
    for base in "$SCRIPT_DIR" "$PWD"; do
        if [ -d "$base/$APP_BUNDLE" ]; then
            log "识别为现成 app bundle：$base/$APP_BUNDLE"
            printf '%s\n' "$base/$APP_BUNDLE"
            return
        fi
    done
    for base in "$SCRIPT_DIR" "$PWD"; do
        tarball="$(find "$base" -maxdepth 1 -type f \( -name "${APP_NAME}-*.tar.gz" -o -name "${APP_NAME}-*.tgz" \) -print -quit 2>/dev/null || true)"
        if [ -n "$tarball" ]; then
            found="$(extract_app "$tarball")"
            printf '%s\n' "$found"
            return
        fi
    done
    die "未找到可安装的来源。用法见 --help"
}

[ "$(uname -s)" = "Darwin" ] || die "此脚本仅支持 macOS"

APP_PATH="$(find_source)"
[ -n "$APP_PATH" ] || die "未解析到 app 路径"

if [ ! -d "$APP_PATH" ]; then
    if [ "$DRY_RUN" -eq 1 ]; then
        warn "dry-run：跳过校验（路径尚不存在：${APP_PATH}）"
    else
        die "app bundle 不存在: $APP_PATH"
    fi
else
    [ -f "$APP_PATH/Contents/Info.plist" ] || die "不是有效的 app bundle: $APP_PATH"
    [ -x "$APP_PATH/Contents/MacOS/$APP_NAME" ] || die "缺少可执行文件: $APP_PATH/Contents/MacOS/$APP_NAME"
fi

# 选定安装目录：优先指定目录；不可写且无 sudo 时回退到 ~/Applications
TARGET_INSTALL_DIR="$INSTALL_DIR"
if ! dir_writable "$INSTALL_DIR" && [ "$SUDO_OK" -eq 0 ]; then
    TARGET_INSTALL_DIR="$HOME/Applications"
    warn "$INSTALL_DIR 不可写且无 sudo，回退到 $TARGET_INSTALL_DIR"
fi
# 确保安装目录存在（否则 cp -R 的目标父目录缺失会失败）
elevate "$TARGET_INSTALL_DIR" mkdir -p "$TARGET_INSTALL_DIR"
DEST="$TARGET_INSTALL_DIR/$APP_BUNDLE"

# 旧版本换过包名（chuanyanX.app → 传言.app）：把遗留的包一并移入废纸篓，避免
# 同一 bundle id 在 LaunchServices 里出现两份、出现两个「开机时启动」候选。
LEGACY_DEST="$TARGET_INSTALL_DIR/${APP_NAME}.app"
if [ "$LEGACY_DEST" != "$DEST" ] && [ -d "$LEGACY_DEST" ]; then
    ts="$(date +%Y%m%d%H%M%S)"
    run mkdir -p "$HOME/.Trash"
    elevate "$TARGET_INSTALL_DIR" mv "$LEGACY_DEST" "$HOME/.Trash/${APP_NAME}-legacy-${ts}.app"
    warn "旧包名的应用已移入废纸篓：$HOME/.Trash/${APP_NAME}-legacy-${ts}.app"
fi

if [ -d "$DEST" ]; then
    ts="$(date +%Y%m%d%H%M%S)"
    run mkdir -p "$HOME/.Trash"
    trash="$HOME/.Trash/${APP_NAME}-old-${ts}.app"
    elevate "$TARGET_INSTALL_DIR" mv "$DEST" "$trash"
    log "旧版本已移入废纸篓：$trash"
fi

log "安装到 $DEST"
elevate "$TARGET_INSTALL_DIR" cp -R "$APP_PATH" "$DEST"
elevate "$TARGET_INSTALL_DIR" chown -R "$(id -un)" "$DEST"
elevate "$TARGET_INSTALL_DIR" xattr -dr com.apple.quarantine "$DEST" 2>/dev/null || true

# 重新登记 LaunchServices：否则 Finder / Dock / 通知设置会继续显示缓存里的旧应用名。
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
if [ -x "$LSREGISTER" ]; then
    if [ "$DRY_RUN" -eq 1 ]; then
        printf '[dry-run]'; printf ' %q' "$LSREGISTER" -f "$DEST"; printf '\n'
    else
        elevate "$TARGET_INSTALL_DIR" "$LSREGISTER" -f "$DEST" >/dev/null 2>&1 || true
    fi
fi

# 签名身份检查：ad-hoc 签名没有稳定身份，其 designated requirement 是二进制的
# cdhash，每次构建都变，钥匙串 ACL 认不出"还是同一个应用"，于是每次重装都重新
# 询问令牌授权。固定身份由 tools/signing/bootstrap-identity.sh 生成。
if [ "$DRY_RUN" -eq 0 ] && codesign -dv "$DEST" 2>&1 | grep -q "Signature=adhoc"; then
    warn "当前是 ad-hoc 签名：每次重装后钥匙串都会重新询问令牌授权。"
    warn "根治：在源码仓库执行一次 tools/signing/bootstrap-identity.sh，再重新构建安装。"
fi

# 选定 CLI 软链目录：优先指定目录；不可写且无 sudo 时回退到 ~/.local/bin
TARGET_CLI_DIR="$CLI_DIR"
if ! dir_writable "$CLI_DIR" && [ "$SUDO_OK" -eq 0 ]; then
    TARGET_CLI_DIR="$HOME/.local/bin"
    warn "$CLI_DIR 不可写且无 sudo，回退到 ${TARGET_CLI_DIR}（需将其加入 PATH）"
fi

log "建立命令行软链到 $TARGET_CLI_DIR"
elevate "$TARGET_CLI_DIR" mkdir -p "$TARGET_CLI_DIR"
elevate "$TARGET_CLI_DIR" ln -sf "$DEST/Contents/MacOS/chuanyanxctl" "$TARGET_CLI_DIR/chuanyanxctl"
elevate "$TARGET_CLI_DIR" ln -sf "$DEST/Contents/MacOS/$APP_NAME" "$TARGET_CLI_DIR/$APP_NAME"

ok "安装完成：$DEST"
cat <<EOF

验证：
  open "$DEST"
  "$TARGET_CLI_DIR/chuanyanxctl" auth list
EOF
if [ "$TARGET_CLI_DIR" != "$CLI_DIR" ]; then
    cat <<EOF

CLI 软链安装在 ${TARGET_CLI_DIR}，若不在 PATH 中请执行：
  echo 'export PATH="${TARGET_CLI_DIR}:\$PATH"' >> ~/.zshrc
EOF
fi
cat <<EOF

首次打开若被 Gatekeeper 拦下，先执行：
  xattr -dr com.apple.quarantine "$DEST"

通知权限：仓库内 setup-permissions.sh 可引导开启。
EOF
