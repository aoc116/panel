#!/usr/bin/env bash
# total 6.9: the panel wrapper owns the runtime lock and private work directory.
source "${PANEL_WORK:?}/lib.sh"
[[ $# == 2 && $1 =~ ^(install|update|uninstall)$ && $2 =~ ^6\.9(\.0)?$ ]] || die '仅支持网站监控报表 6.9'
umask 022
nginx=$S/nginx/sbin/nginx
jit=$S/nginx/luajit
inc=$jit/include/luajit-2.1
plugin=$P/plugin/total
runtime=$S/total
conf=$P/vhost/nginx/total.conf
apache=$P/vhost/apache/total.conf
py=$P/pyenv/bin/python3
[[ -x $py ]] || py=$PY
for path in "$P/plugin" "$plugin" "$runtime" "$P/vhost" "$P/vhost/nginx" "$P/vhost/apache" "$conf" "$apache"; do
    [[ ! -L $path ]] || die "拒绝操作软链接 $path"
done

reload_nginx() {
    if [[ -x /etc/init.d/nginx ]]; then
        /etc/init.d/nginx reload && return 0
    fi
    "$nginx" -s reload
}
hook() {
    (cd "$P" && "$py" "$plugin/$1" "${@:2}" 9>&-) || echo "警告：$1 执行失败，请检查日志" >&2
}
if [[ $1 == uninstall ]]; then
    if [[ -f $plugin/total_task.py && ! -L $plugin/total_task.py ]]; then hook total_task.py remove; fi
    for path in "$conf" "$apache"; do
        if [[ -f $path ]]; then mv "$path" "$PANEL_WORK/$(basename "$(dirname "$path")").conf"; fi
    done
    if [[ -x $nginx ]] && { pgrep -x nginx >/dev/null || pgrep -x tengine >/dev/null ||
            { [[ -s $S/nginx/logs/nginx.pid ]] && read -r pid < "$S/nginx/logs/nginx.pid" &&
              [[ $pid =~ ^[1-9][0-9]*$ ]] && kill -0 "$pid" 2>/dev/null; }; }; then
        if ! "$nginx" -t || ! reload_nginx; then
            for path in "$conf" "$apache"; do
                saved=$PANEL_WORK/$(basename "$(dirname "$path")").conf
                if [[ -f $saved ]]; then mv "$saved" "$path"; fi
            done
            die 'Nginx 配置检查或重载失败，已还原配置'
        fi
    fi
    rm -rf -- "$plugin"
    if [[ -d $runtime ]]; then
        find "$runtime" -mindepth 1 -maxdepth 1 ! -name logs -exec rm -rf -- {} +
    fi
    echo "网站监控报表已卸载，保留 $runtime/logs"
    exit 0
fi

[[ -x $nginx && -f $inc/lua.h ]] || die '请先安装支持 Lua 的 Nginx（含 LuaJIT 2.1 开发头文件）'
modules=$("$nginx" -V 2>&1)
[[ $modules == *lua-nginx-module* || $modules == *http_lua_module* || $modules == *openresty* ]] ||
    die '当前 Nginx 未检测到 Lua 模块，请先更新支持 Lua 的 Nginx'
if ! command -v gcc >/dev/null || ! command -v unzip >/dev/null || [[ ! -f /usr/include/sqlite3.h ]]; then
    detect
    if [[ $pm == apt-get ]]; then
        apt_run update
        apt_run install gcc unzip libsqlite3-dev
    else
        "$pm" install -y gcc unzip sqlite-devel
    fi
fi

asset() {
    local file=$1 digest=$2 base src= tag=runtimes-2026.12
    if [[ -n ${PANEL_ASSETS:-} ]]; then
        for base in "$PANEL_ASSETS" "$PANEL_ASSETS/$tag" "$PANEL_ASSETS/runtimes"; do
            if [[ -f $base/$file ]]; then src=$base/$file; break; fi
        done
    fi
    if [[ -n $src ]]; then
        cp -- "$src" "$PANEL_WORK/$file"
    else
        curl -fsSL --proto '=https' --proto-redir '=https' --retry 2 --connect-timeout 15 --max-time 180 \
            "https://github.com/aoc116/panel/releases/download/$tag/$file" -o "$PANEL_WORK/$file"
    fi
    printf '%s  %s\n' "$digest" "$PANEL_WORK/$file" | sha256sum -c - || die "SHA256 校验失败 $file"
}
asset total-6.9.zip 78c41b9177819d8ff84068a745d3e8fcec58033d595deec799256adbe2f821a3
asset lsqlite3_fsl09y.zip c70a9753ce5130bf28b8b1bef96bb875c0f2a8ff631076903c52822983410bff

cd "$PANEL_WORK"
"$py" - <<'PY'
import json, re, stat, zipfile
from pathlib import Path

for archive, folder in [('total-6.9.zip', 'total'), ('lsqlite3_fsl09y.zip', 'lsqlite3_fsl09y')]:
    with zipfile.ZipFile(archive) as z:
        seen = set()
        if len(z.infolist()) > 1024 or sum(m.file_size for m in z.infolist()) > 64 * 1024**2:
            raise SystemExit('Archive exceeds size limit')
        for m in z.infolist():
            raw = m.orig_filename
            name = raw[:-1] if raw.endswith('/') else raw
            if (not raw.startswith(folder + '/') or re.search(r'[\\:\x00-\x1f]', raw)
                    or any(p in ('', '.', '..') for p in name.split('/')) or name in seen
                    or stat.S_IFMT(m.external_attr >> 16) not in (0, stat.S_IFDIR if m.is_dir() else stat.S_IFREG)):
                raise SystemExit('Unsafe archive member: ' + repr(raw))
            seen.add(name)
            if not m.is_dir() and (folder == 'total' or name == folder + '/lsqlite3.c'):
                z.extract(m)

base = Path('total')
info = json.loads((base / 'info.json').read_bytes())
if info['name'] != 'total' or info['versions'] != '6.9':
    raise SystemExit('Unexpected plugin version')
info.update(type='免费插件', home='')
(base / 'info.json').write_text(json.dumps(info, ensure_ascii=False, indent=2), encoding='utf8')
# Never run the bundled downloader or replace the panel's class/monitor.py.
(base / 'install.sh').write_text(
    '#!/bin/bash\nexec bash /www/server/panel/install/install_soft.sh 0 "${1:-install}" total 6.9\n')
for f in [base / 'index.html'] + list(base.glob('language/*/total.json')):
    text = re.sub(r'https?://(?:www\.)?bt\.cn/[^"\s]*', '#', f.read_text(encoding='utf8'))
    f.write_text(text, encoding='utf8')

main = base / 'total_main.py'
s = main.read_text(encoding='utf8')
s = s.replace('from panelAuth import panelAuth', '')
s = s.replace('if type(sum_data) != dict:', 'if not isinstance(sum_data, dict):\n            sum_data = {}')
# Keep the bundled spider lists; never submit credentials or visitor IPs.
for name, result in [('__get_mod', 'dict(status=False, msg="离线模式")'),
                     ('update_spiders_from_cloud', 'dict(status=False, msg="使用本地蜘蛛库")'),
                     ('get_online_ip_library', 'None'), ('get_ip_data_from_server', 'None')]:
    start = s.index('\n', s.index('    def ' + name + '('))
    end = s.index('\n    def ', start)
    s = s[:start] + '\n        return ' + result + '\n' + s[end:]
main.write_text(s, encoding='utf8')
# The installer owns nginx configuration, monitoring state and reload order.
patch = base / 'total_patch.py'
s = patch.read_text(encoding='utf8')
i = s.index('        if monitor_status and global_settings:')
s = s[:i] + s[s.index('        excute_res1 = check_database()', i):]
s = s[:s.index('    finally:\n        if monitor_status and settings:')]
s = s.replace('        get_spiders_from_cloud()', '        # use packaged xspiders')
s = s.replace('        excute_res4 = write_process_white()', '        excute_res4 = True  # leave other plugins alone')
s = s.replace('    public.writeFile("/www/server/total/config.json", json.dumps(config))',
              '    # Keep user settings on disk; render the merged Lua settings below.')
i = s.index('    if "global" not in config.keys():')
s = s[:i] + s[s.index('    global_config = config["global"]', i):]
s = s.replace('for site, site_config in config.items():', 'for site, site_config in list(config.items()):')
patch.write_text(s, encoding='utf8')
# A preserved task_config.json may predate cron registration. Resolve only
# this plugin's named job, never delete an unrelated job via a reused id.
task = base / 'total_task.py'
s = task.read_text(encoding='utf8')
i = s.index('def remove_background_task():')
j = s.index('    if "task_id"', i)
k = s.index('            c = crontab()', j)
s = s[:j] + """    name = tool.getMsg("SCHEDULED_TASK_NAME")
    res = public.M("crontab").field("id, name").where("name=?", (name,)).find()
    if res:
        if res.get("name") == name:
""" + s[k:]
task.write_text(s, encoding='utf8')
for path in (main, patch, task):
    compile(path.read_bytes(), str(path), 'exec')
PY

cat > total/pluginAuth.py <<'PY'
"""Local dispatch for the bundled total reports only."""
class Plugin:
    def __init__(self, name):
        if name != 'total':
            raise ValueError('Unsupported local plugin')

    def get_fun(self, f):
        import total_main
        return getattr(total_main.total_main(), f)
PY
gcc -O2 -fPIC '-DLSQLITE_VERSION="0.9.5"' -I"$inc" -c lsqlite3_fsl09y/lsqlite3.c -o lsqlite3.o
gcc -shared -o lsqlite3.so lsqlite3.o -lsqlite3
if [[ -x $jit/bin/luajit ]]; then
    LD_LIBRARY_PATH="$jit/lib" "$jit/bin/luajit" -e 'package.cpath="./?.so"; assert(require("lsqlite3").open_memory():close()==0)'
fi

mkdir -p "$P/plugin" "$P/vhost/nginx" "$runtime"
for item in "$plugin/config.json" "$plugin/task_config.json" "$runtime"/{logs,config.json,debug.log,closing,domains.lua,total_config.lua}; do
    [[ ! -L $item ]] || die "拒绝操作软链接 $item"
done
for file in config.json task_config.json; do
    if [[ -f $plugin/$file ]]; then cp -p "$plugin/$file" "total/$file"; fi
done
# Stage beside the destination. Old logs and all unrelated runtime data stay in place.
backup=$(mktemp -d "$S/.total-backup.XXXXXXXX")
mkdir "$backup/files"
declare -a changed=()
restore() {
    local rc=$? name
    trap - EXIT
    if (( rc )); then
        set +e
        for name in "${changed[@]}"; do
            rm -rf -- "$runtime/$name"
            if [[ -e $backup/files/$name ]]; then mv "$backup/files/$name" "$runtime/$name"; fi
        done
        if [[ -e $backup/conf.changed ]]; then
            rm -f "$conf"
            if [[ -f $backup/total.conf ]]; then cp -p "$backup/total.conf" "$conf"; fi
        fi
        if [[ -e $backup/plugin.changed ]]; then
            rm -rf -- "$plugin"
            if [[ -d $backup/plugin ]]; then mv "$backup/plugin" "$plugin"; fi
        fi
        echo "安装失败，已尝试恢复原配置，请检查 $backup" >&2
    else
        rm -rf -- "$backup"
    fi
    exit "$rc"
}
trap restore EXIT
if [[ -d $plugin ]]; then mv "$plugin" "$backup/plugin"; fi
touch "$backup/plugin.changed"
mv total "$plugin"
chmod 755 "$plugin"
mkdir -p "$runtime/logs"
touch "$runtime/debug.log"
for src in "$plugin"/total2/* "$PANEL_WORK/lsqlite3.so"; do
    name=${src##*/}
    if [[ -e $runtime/$name || -L $runtime/$name ]]; then
        [[ ! -L $runtime/$name ]] || die "拒绝操作软链接 $name"
        mv "$runtime/$name" "$backup/files/$name"
    fi
    changed+=("$name")
    if [[ -d $src && -d $backup/files/$name ]]; then
        cp -a "$src" "$runtime/$name"
        cp -an "$backup/files/$name/." "$runtime/$name/"
    else
        cp -a "$src" "$runtime/$name"
    fi
done
if [[ ! -f $runtime/config.json ]]; then
    changed+=(config.json)
    cp "$plugin/total_config.json" "$runtime/config.json"
fi
if [[ -f $conf ]]; then cp -p "$conf" "$backup/total.conf"; fi
touch "$backup/conf.changed"
if [[ -e $runtime/closing ]]; then
    rm -f "$conf"
else
    install -m644 "$plugin/total_nginx.conf" "$conf"
fi
# Reject a conflicting Nginx directive before running migrations or adding cron jobs.
"$nginx" -t || die 'Nginx 配置检查失败，正在回滚'
for file in tools.min.js china.js; do
    if [[ -d $P/BTPanel/static/js && ! -e $P/BTPanel/static/js/$file ]]; then
        install -m644 "$plugin/$file" "$P/BTPanel/static/js/$file"
    fi
done
for file in total_config.lua domains.lua; do
    if [[ -f $runtime/$file ]]; then cp -p "$runtime/$file" "$backup/files/$file"; fi
    changed+=("$file")
done
hook total_migrate.py
hook total_patch.py
# Migration may fail on a new or older panel. Bootstrap missing Lua tables only.
if [[ ! -s $runtime/total_config.lua || ! -s $runtime/domains.lua ]]; then
    (cd "$P" && "$py" - "$plugin" "$runtime" <<'PY'
import json, sys
from pathlib import Path
sys.path.insert(0, sys.argv[1])
from lua_maker import LuaMaker
root = Path(sys.argv[2])
for name, value in [('total_config.lua', json.loads((root / 'config.json').read_bytes())),
                    ('domains.lua', [])]:
    dest = root / name
    if not dest.exists() or not dest.stat().st_size:
        dest.write_text('return ' + LuaMaker.makeLuaTable(value), encoding='utf8')
PY
    ) || echo '警告：无法生成 Lua 配置，请检查插件迁移日志' >&2
fi
# Some versions of the migration scripts rewrite task settings on every run.
for file in config.json task_config.json; do
    if [[ -f $backup/plugin/$file ]]; then cp -p "$backup/plugin/$file" "$plugin/$file"; fi
done
chown -Rh www:www "$runtime"
find "$runtime" -type f -name '*.lua' -exec chown root:root {} + -exec chmod 644 {} +
chown root:root "$runtime/lsqlite3.so"
chmod 755 "$runtime/lsqlite3.so"
"$nginx" -t || die 'Nginx 配置检查失败，正在回滚'
reload_nginx || die 'Nginx 重载失败，正在回滚'
echo "网站监控报表 6.9 安装成功"
