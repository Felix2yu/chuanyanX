#!/bin/bash
# 传言 (chuanyanX) 本地一键安装
# 自动识别三种来源：源码仓库 / 现成 .app / 预构建 tar.gz
set -euo pipefail

APP_NAME="chuanyanX"
APP_BUNDLE="${APP_NAME}.app"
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
  xxx.tar.gz  解压后使用其中的 chuanyanX.app

选项:
  -n, --dry-run   只打印将要执行的操作，不做任何写入
  -h, --help      显示帮助

环境变量:
  INSTALL_DIR  安装目标目录（默认 /Applications）
  CLI_DIR      CLI 软链目录（默认 /usr/local/bin）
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

if [ "$DRY_RUN" -eq 0 ]; then
    sudo -v || die "需要管理员权限"
fi

DEST="$INSTALL_DIR/$APP_BUNDLE"
if [ -d "$DEST" ]; then
    ts="$(date +%Y%m%d%H%M%S)"
    run mkdir -p "$HOME/.Trash"
    trash="$HOME/.Trash/${APP_NAME}-old-${ts}.app"
    run sudo mv "$DEST" "$trash"
    log "旧版本已移入废纸篓：$trash"
fi

log "安装到 $DEST"
run sudo cp -R "$APP_PATH" "$DEST"
run sudo chown -R "$(id -un)" "$DEST"
run sudo xattr -dr com.apple.quarantine "$DEST" 2>/dev/null || true

log "建立命令行软链到 $CLI_DIR"
run sudo mkdir -p "$CLI_DIR"
run sudo ln -sf "$DEST/Contents/MacOS/chuanyanxctl" "$CLI_DIR/chuanyanxctl"
run sudo ln -sf "$DEST/Contents/MacOS/$APP_NAME" "$CLI_DIR/$APP_NAME"

ok "安装完成：$DEST"
cat <<EOF

验证：
  open "$DEST"
  "$CLI_DIR/chuanyanxctl" auth list

首次打开若被 Gatekeeper 拦下，先执行：
  xattr -dr com.apple.quarantine "$DEST"

通知权限：仓库内 setup-permissions.sh 可引导开启。
EOF
