#!/usr/bin/env bash
set -Eeuo pipefail
source "${PANEL_WORK:?}/lib.sh"
umask 022
name=supervisor
[[ $# == 2 && $1 =~ ^(install|update|uninstall)$ && $2 =~ ^(2|2\.2)$ ]] || die "不支持的 $name 操作或版本"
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

plugin=$P/plugin/$name
no_links "$P/plugin" "$plugin"
unpack_plugin() {
    local archive=$1
    mkdir -p "$P/plugin"
    stage=$(mktemp -d "$P/plugin/.$name.XXXXXXXX")
    "$PY" - "$archive" "$stage" "$name" <<'PY'
import json, stat, sys, zipfile
from pathlib import Path
archive, root, name = sys.argv[1:]
root = Path(root)
files = [name + '_main.py', 'index.html', 'info.json', 'icon.png',
         'config.json' if name == 'supervisor' else 'version_list.json']
with zipfile.ZipFile(archive) as z:
    for f in files:
        m = z.getinfo(name + '/' + f)
        if stat.S_IFMT(m.external_attr >> 16) not in (0, stat.S_IFREG) or m.file_size > 8*1024*1024:
            raise ValueError(f)
        (root / f).write_bytes(z.read(m))
info = root / 'info.json'
obj = json.loads(info.read_bytes())
obj.update(home='', type='免费插件')
info.write_text(json.dumps(obj, ensure_ascii=False, indent=2), encoding='utf8')
PY
    cat > "$stage/install.sh" <<'SH'
#!/bin/bash
set -eu
case ${1:-} in install|update|uninstall) ;; *) exit 2 ;; esac
exec /bin/bash /www/server/panel/install/install_soft.sh 0 "$1" supervisor 2.2
SH
    chmod 0644 "$stage"/*
    chmod 0755 "$stage" "$stage/install.sh" "$stage/${name}_main.py"
}
publish_plugin() {
    mkdir -p "$plugin"
    chmod 0755 "$plugin"
    local f
    for f in "$stage"/*; do
        if [[ ${f##*/} == config.json && -e $plugin/config.json ]]; then continue; fi
        mv -fT "$f" "$plugin/${f##*/}"
    done
    rm -f -- "$plugin/repair.sh" "$plugin/upgrade.sh"
}

pybin=$P/pyenv/bin
conf=/etc/supervisor/supervisord.conf
unit=/etc/systemd/system/supervisord.service
backup=$P/data/supervisor-preserved
no_links "$unit" "$backup" "$plugin/profile" "$plugin/log" "$plugin/config.json"
systemd=0
if [[ -d /run/systemd/system ]] && command -v systemctl >/dev/null; then systemd=1; fi
ctl() { "$pybin/supervisorctl" -c "$conf" "$@"; }
running() {
    local pid
    pid=$(ctl pid 2>/dev/null) && [[ $pid =~ ^[1-9][0-9]*$ ]] && kill -0 "$pid" 2>/dev/null
}
owned_unit() {
    [[ -f $unit ]] && grep -Fq "ExecStart=$pybin/supervisord -c $conf" "$unit"
}
if [[ $1 == uninstall ]]; then
    if owned_unit; then
        if (( systemd )); then systemctl disable --now supervisord.service; fi
        rm -f -- "$unit"
        if (( systemd )); then systemctl daemon-reload; fi
    fi
    if [[ -f $plugin/.panel-supervisor && -f $conf ]] && running; then
        ctl shutdown
        for i in {1..30}; do running || break; sleep 1; done
        if running; then die 'Supervisor 尚未停止，保留插件目录'; fi
    fi
    for tool in supervisord supervisorctl; do
        if [[ -L $bin/$tool && $(readlink "$bin/$tool") == "$pybin/$tool" ]]; then rm -f "$bin/$tool"; fi
    done
    if [[ -d $plugin ]]; then
        mkdir -p "$backup"
        chmod 0700 "$backup"
        save=$(mktemp -d "$backup/saved.XXXXXXXX")
        for f in profile log config.json terminal.out; do
            if [[ -e $plugin/$f ]]; then mv "$plugin/$f" "$save/"; fi
        done
        printf '%s\n' "${save##*/}" > "$backup/latest"
        rm -rf -- "$plugin"
        echo "守护配置和日志备份在 $save"
    fi
    exit 0
fi

[[ -x $pybin/supervisord && -x $pybin/supervisorctl ]] || die '面板 pyenv 缺少 supervisor，请先修复面板依赖'
"$PY" - <<'PY'
from supervisor import options
import re
if tuple(map(int, re.findall('[0-9]+', options.VERSION)[:3])) < (4,2,5):
    raise SystemExit('面板需要 supervisor >= 4.2.5')
PY
if [[ -e $unit ]] && ! owned_unit; then die "请先处理已有非面板服务 $unit"; fi
if [[ ! -f $plugin/.panel-supervisor && -f $conf ]] && running; then
    die '检测到已有 Supervisor，请先核实服务归属并停服后重试'
fi
if (( systemd )) && ! owned_unit && systemctl cat supervisord.service >/dev/null 2>&1; then
    die '系统中已有其他 supervisord 服务'
fi
stage=
trap 'if [[ -n $stage ]]; then rm -rf -- "$stage"; fi' EXIT
fetch_asset supervisor-2.2.zip 04d4cf4d7b940eb671602adab796c2d3ad8f894291de3f2d8517fc67bf1b8076 "$PANEL_WORK/supervisor.zip"
unpack_plugin "$PANEL_WORK/supervisor.zip"
"$PY" - "$stage/supervisor_main.py" <<'PY'
import ast, sys
from pathlib import Path
p = Path(sys.argv[1])
s = p.read_text(encoding='utf8')
s = s.replace("self.supervisorctl_path='/www/server/panel/pyenv/bin/supervisorctl'",
              "self.supervisorctl_path='/www/server/panel/pyenv/bin/supervisorctl -c /etc/supervisor/supervisord.conf'")
ast.parse(s)
p.write_text(s, encoding='utf8')
PY
mkdir -p /etc/supervisor /var/log/supervisor /var/run "$bin" "$plugin"
if [[ -f $backup/latest ]]; then
    saved=$(cat "$backup/latest")
    [[ $saved =~ ^saved\.[a-zA-Z0-9]+$ ]] || die '无效的备份名称'
    for f in profile log config.json terminal.out; do
        if [[ -e $backup/$saved/$f && ! -e $plugin/$f ]]; then
            cp -a "$backup/$saved/$f" "$plugin/"
        fi
    done
fi
mkdir -p "$plugin/profile" "$plugin/log"
publish_plugin
if [[ ! -e $conf && ! -L $conf ]]; then
    (umask 077; set -C; cat > "$conf" <<'CONF'
[unix_http_server]
file=/var/run/supervisor.sock
chmod=0700

[supervisord]
logfile=/var/log/supervisor/supervisord.log
pidfile=/var/run/supervisord.pid
childlogdir=/var/log/supervisor

[rpcinterface:supervisor]
supervisor.rpcinterface_factory=supervisor.rpcinterface:make_main_rpcinterface

[supervisorctl]
serverurl=unix:///var/run/supervisor.sock

[include]
files = /www/server/panel/plugin/supervisor/profile/*.ini
CONF
    )
fi
[[ -f $conf ]] || die 'Supervisor 配置无效'
if ! grep -Fq "$plugin/profile/*.ini" "$conf"; then
    echo "警告：已保留原配置，请确认 [include] 包含 $plugin/profile/*.ini" >&2
fi
for tool in supervisorctl supervisord; do
    if [[ ! -e $bin/$tool && ! -L $bin/$tool ]]; then ln -s "$pybin/$tool" "$bin/$tool"; fi
done
if (( systemd )); then
    cat > "$unit" <<'UNIT'
[Unit]
Description=Panel Supervisor
After=network.target

[Service]
Type=simple
ExecStart=/www/server/panel/pyenv/bin/supervisord -c /etc/supervisor/supervisord.conf -n
ExecReload=/www/server/panel/pyenv/bin/supervisorctl -c /etc/supervisor/supervisord.conf reload
KillMode=mixed
Restart=on-failure
TimeoutStopSec=90

[Install]
WantedBy=multi-user.target
UNIT
    systemctl daemon-reload
    systemctl enable --now supervisord.service
    systemctl is-active --quiet supervisord.service
elif ! running; then
    "$pybin/supervisord" -c "$conf" 9>&-
fi
for i in {1..15}; do
    if running; then
        touch "$plugin/.panel-supervisor"
        echo 'Supervisor 进程与控制接口自检通过'
        exit 0
    fi
    sleep 1
done
die 'Supervisor 未响应，请检查原配置与日志'
