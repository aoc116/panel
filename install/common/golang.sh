#!/usr/bin/env bash
set -Eeuo pipefail
source "${PANEL_WORK:?}/lib.sh"
umask 022
name=golang
[[ $# == 2 && $1 =~ ^(install|update|uninstall)$ && $2 =~ ^(1\.26(\.12)?)$ ]] || die "不支持的 $name 操作或版本"
bin=/usr/local/bin
profile=/etc/profile.d/$name.sh
managed_link() {
    [[ -L $1 && $(readlink -m -- "$1") == "$2/"* ]]
}
no_links() {
    local path
    for path; do [[ ! -L $path ]] || die "拒绝操作软链接 $path"; done
}
fetch_asset() {
    local file=$1 sum=$2 out=$3 dir src= tag=runtimes-2026.12
    if [[ -n ${PANEL_ASSETS:-} ]]; then
        for dir in "$PANEL_ASSETS" "$PANEL_ASSETS/$tag" "$PANEL_ASSETS/runtimes"; do
            if [[ -f $dir/$file ]]; then src=$dir/$file; break; fi
        done
    fi
    if [[ -n $src ]]; then
        cp -- "$src" "$out"
    else
        curl -fsSL --proto '=https' --proto-redir '=https' --retry 2 --connect-timeout 15 --max-time 900 \
            "https://github.com/aoc116/panel/releases/download/$tag/$file" -o "$out"
    fi
    printf '%s  %s\n' "$sum" "$out" | sha256sum -c -
}

root=/usr/local/go
no_links "$root" "$profile"
if [[ $1 == uninstall ]]; then
    for tool in go gofmt; do
        if managed_link "$bin/$tool" "$root"; then rm -f -- "$bin/$tool"; fi
    done
    rm -f -- "$profile"
    rm -rf -- "$root"
    exit 0
fi
case $(uname -m) in
    x86_64) arch=amd64; sha=625e6b3f7170876645a980a9c5813c1bba8b3182ba2d06f002b8dcbb599b9f1f ;;
    aarch64|arm64) arch=arm64; sha=f9d17b1a3568a74cf5ff519f43de64dd6b90460fb0fc875324b3df8aba991428 ;;
    *) die '仅支持 amd64/arm64' ;;
esac
mkdir -p "$bin" /etc/profile.d
for tool in go gofmt; do
    if [[ -e $bin/$tool || -L $bin/$tool ]]; then
        managed_link "$bin/$tool" "$root" || die "保留已有命令 $bin/$tool，请先处理冲突"
    fi
done
tmp=$(mktemp -d /usr/local/.go-stage.XXXXXXXX)
# Linux renameat2(REgolang_EXCHANGE) keeps the existing tree available until commit.
swap_go() {
    "$PY" - "$tmp/go" "$root" <<'PY'
import ctypes, os, sys
a, b = map(os.fsencode, sys.argv[1:])
if not os.path.exists(b):
    os.rename(a, b)
elif not os.path.exists(a):
    os.rename(b, a)
else:
    libc = ctypes.CDLL(None, use_errno=True)
    if libc.renameat2(-100, a, -100, b, 2):
        raise OSError(ctypes.get_errno(), 'renameat2')
PY
}
switched=0
cleanup() {
    local rc=$? f
    trap - EXIT
    if (( rc && switched )); then
        swap_go || { echo "恢复失败，旧目录保留在 $tmp" >&2; exit 1; }
        for f in "$profile" "$bin/go" "$bin/gofmt"; do
            rm -f -- "$f"
            if [[ -e $tmp/old-${f##*/} || -L $tmp/old-${f##*/} ]]; then
                cp -a "$tmp/old-${f##*/}" "$f"
            fi
        done
    fi
    rm -rf -- "$tmp"
    exit "$rc"
}
trap cleanup EXIT
fetch_asset "go1.26.12.linux-$arch.tar.gz" "$sha" "$tmp/go.tar.gz"
tar --no-same-owner -xzf "$tmp/go.tar.gz" -C "$tmp"
[[ -x $tmp/go/bin/go && -x $tmp/go/bin/gofmt ]] || die 'Go 包不完整'
echo 1.26.12 > "$tmp/go/version.pl"
for f in "$profile" "$bin/go" "$bin/gofmt"; do
    if [[ -e $f || -L $f ]]; then cp -a "$f" "$tmp/old-${f##*/}"; fi
done
swap_go
switched=1
for tool in go gofmt; do ln -sfnT "$root/bin/$tool" "$bin/$tool"; done
echo 'export PATH="/usr/local/go/bin:$PATH"' > "$profile"
chmod 0644 "$profile"
env -u GOROOT GOTOOLCHAIN=local "$root/bin/go" version | grep -F "go version go1.26.12 linux/$arch"
