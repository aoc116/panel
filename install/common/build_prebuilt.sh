#!/usr/bin/env bash
# Run only in a disposable, clean build container. Never bind-mount /www.
set -Eeuo pipefail
[[ $EUID == 0 && $# == 2 && -f /.dockerenv && ! -e /www/server ]] || {
    echo "Usage inside a fresh Docker container: bash build_prebuilt.sh OS RUNTIME" >&2
    exit 2
}
common=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$common/../.." && pwd)
source "$common/lib.sh"
os=$(detect_os_key)
[[ $os && $os == "$1" ]] || die "Unexpected image/architecture: $os"
case $2 in
    nginx) script=nginx branch=1.31 tree=nginx ;;
    php74|php83|php84) script=php branch=${2:3:1}.${2:4:1} tree=php/${2:3} ;;
    mariadb) script=mysql branch=mariadb_11.4 tree=mysql ;;
    redis) script=redis branch=8.12 tree=redis ;;
    *) die "Unknown runtime $2" ;;
esac
expected=$(prebuilt_target "$script" "$branch")
case $os in
    el*)
        dnf install -y dnf-plugins-core
        if [[ $os == el8 ]]; then repo=powertools; py=python39; else repo=crb; py=python3; fi
        dnf config-manager --set-enabled "$repo"
        dnf install -y --allowerasing curl
        dnf install -y "$py" ca-certificates shadow-utils which findutils diffutils file tar gzip \
            xz bzip2 util-linux perl-core procps-ng
        if [[ $os == el8 ]]; then ln -sf /usr/bin/python3.9 /usr/local/bin/python3; fi
        if [[ $script == mysql ]]; then dnf install -y libzstd-devel lz4-devel libcurl-devel; fi
        ;;
    *)
        export DEBIAN_FRONTEND=noninteractive
        apt-get update
        apt-get install -y --no-install-recommends python3 ca-certificates curl passwd file \
            tar gzip util-linux perl procps
        ;;
esac
# Never pass a GitHub token to downloaded code.
unset GH_TOKEN GITHUB_TOKEN
export PANEL_WORK PANEL_PREBUILT_STAGE_ONLY=1 PANEL_BUILD_FROM_SOURCE=1
PANEL_WORK=$(mktemp -d)
trap 'rm -rf -- "$PANEL_WORK"' EXIT
mkdir -p "$P/data"
touch "$P/data/default.db"
for user in www mysql redis; do account "$user"; done
cp "$common/lib.sh" "$common/runtime_fetch.py" "$PANEL_WORK/"
cd "$root"
cp runtimes/runtimes_latest.json "$PANEL_WORK/"
# Fail closed if a release version was removed from this checkout's catalog.
python3 - "$expected" <<'PY'
import json, re, sys
with open('runtimes/runtimes_latest.json', encoding='utf-8') as fp:
    catalog = json.dumps(json.load(fp))
engine, version = sys.argv[1].split()
if not re.search(r'(?<![0-9])' + re.escape(version) + r'(?![0-9])', catalog):
    raise SystemExit('Missing catalog version: ' + sys.argv[1])
PY
# GCC 8 cannot parse Redis's default -flto=auto.
if [[ $script == redis && $os == el8 ]]; then export OPTIMIZATION=-O2; fi
bash "$common/$script.sh" install "$branch"
read -r engine full < "$PANEL_WORK/staged"
[[ "$engine $full" == "$expected" ]] || die "Wrong staged runtime"
image=$PANEL_WORK/image$S
trees=("$tree")
case $script in
    nginx) rm -f "$image/nginx/conf/nginx.conf" ;;
    php)
        rm -f "$image/$tree/etc/"{php.ini,php-fpm.conf}
        if [[ $2 == php74 && $os != el8 ]]; then
            cp -a "$S/php/openssl11" "$image/php/"
            rm -f "$image/php/openssl11/ssl/cert.pem"
            trees+=(php/openssl11)
        fi ;;
    mysql) [[ ! -e $image/mysql/data/mysql ]] || die "Unexpected database" ;;
    redis) rm -f "$image/redis/redis.conf" ;;
esac
# Rebase absolute links created by some upstream install targets, reject external links.
python3 - "$image" "${trees[@]}" <<'PY'
import os, sys
from pathlib import Path
for tree in sys.argv[2:]:
    base = Path(sys.argv[1]) / tree
    for p in base.rglob('*'):
        if p.is_symlink():
            link = Path(os.readlink(str(p)))
            if link.is_absolute():
                dest = base / link.relative_to(Path('/www/server') / tree)
                p.unlink()
                p.symlink_to(os.path.relpath(str(dest), str(p.parent)))
            p.resolve().relative_to(base)
PY
out=${PANEL_OUTPUT:-/out}
mkdir -p "$out"
file=prebuilt-$engine-$full-$os-x86_64.tar.gz
tar --hard-dereference --owner=0 --group=0 -czf "$out/$file" -C "$image" "${trees[@]}"
tar -tzf "$out/$file" >/dev/null
(cd "$out" && sha256sum "$file")
