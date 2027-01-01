#!/usr/bin/env bash
source "$PANEL_WORK/lib.sh"
pkg=nginx svc=nginx prefix=$S/nginx
prepare "$@"
check_luajit() {
    local root=$1 libs
    shift
    libs=$(env -u LD_LIBRARY_PATH "$@" ldd "$root/sbin/nginx") || die 'ldd failed'
    awk -v lib="$root/luajit/lib/libluajit-5.1.so.2" '
        $1 == "libluajit-5.1.so.2" && $3 == lib { found=1 }
        END { exit !found }
    ' <<<"$libs" || die "Unexpected LuaJIT linkage: $libs"
}

if (( ! prebuilt )); then
# Keep all Lua artifacts in the same release tree as nginx.
lua_source() {
    local file=$1 sum=$2 dir=$3 base src=
    if [[ -n ${PANEL_ASSETS:-} ]]; then
        for base in "$PANEL_ASSETS" "$PANEL_ASSETS/runtimes" "$PANEL_ASSETS/runtimes-2026.12"; do
            if [[ -f $base/$file ]]; then src=$base/$file; break; fi
        done
        [[ -n $src ]] || die "Missing offline asset: $file"
        cp -- "$src" "$d/$file"
    else
        curl --proto '=https' --proto-redir '=https' --connect-timeout 15 --max-time 300 \
            -fsSL --retry 2 "https://github.com/aoc116/panel/releases/download/runtimes-2026.12/$file" \
            -o "$d/$file" || die "Download failed: $file"
    fi
    printf '%s  %s\n' "$sum" "$d/$file" | sha256sum -c - || die "SHA256 mismatch: $file"
    mkdir "$d/$dir"
    tar -xzf "$d/$file" -C "$d/$dir" --strip-components=1 --no-same-owner
}

lua_source luajit2-2.1-20261117.tar.gz dcc413a1bef46447cbd9172a38c02618c2bb9cb6b193c91d28ae197a347b693c luajit2
lua_source ngx_devel_kit-0.3.4.tar.gz 14a28063294f645d457b1eb10e3c23bbba44398f1c5f021421b58b6f8ab31662 ndk
lua_source lua-nginx-module-0.10.32rc9.tar.gz f14b683acabc5b277525556db1339192e2145dcccc06f54094df815d4f683414 lua-nginx-module
lua_source lua-resty-core-0.1.35rc4.tar.gz 13b1245c93c5dda0868adc79e2539e08f7deb318c7d8aefe00b4aefd93e50592 core
lua_source lua-resty-lrucache-0.15.tar.gz 8cf1a22e0d5b8f35cb0b2e14c58fcb3aa505a8fb6e956817f0cdb1f06593f072 lrucache
lua_source lua-cjson-2.1.0.20.tar.gz a99fb872aa731274ac70453cd4e6b2e0e8fb978893063d512ca67c7c332510e1 cjson

make -C "$d/luajit2" -j"$J" PREFIX="$prefix/luajit" MULTILIB=lib
make -C "$d/luajit2" PREFIX="$prefix/luajit" MULTILIB=lib DESTDIR="$d/image" install
export LUAJIT_LIB="$stage/luajit/lib" LUAJIT_INC="$stage/luajit/include/luajit-2.1"
make -C "$d/cjson" -j"$J" LUA_INCLUDE_DIR="$LUAJIT_INC" cjson.so
install -Dm755 "$d/cjson/cjson.so" "$LUAJIT_LIB/lua/5.1/cjson.so"
lua_dir=$stage/luajit/share/lua/5.1
mkdir -p "$lua_dir"
# resty.core also depends on the ngx/ namespace.
cp -R "$d/core/lib/." "$lua_dir/"
cp -R "$d/lrucache/lib/." "$lua_dir/"

LD_LIBRARY_PATH="$LUAJIT_LIB${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" ./configure --prefix="$prefix" --sbin-path="$prefix/sbin/nginx" --conf-path="$prefix/conf/nginx.conf" \
    --pid-path="$prefix/logs/nginx.pid" --with-http_ssl_module --with-http_v2_module \
    --with-http_realip_module --with-http_gzip_static_module --with-http_stub_status_module \
    --with-http_sub_module --with-stream --with-stream_ssl_module --with-cc-opt=-Wno-error \
    --with-ld-opt="-L$LUAJIT_LIB -Wl,-rpath,$prefix/luajit/lib" \
    --add-module="$d/ndk" --add-module="$d/lua-nginx-module"
compile
fi
check_luajit "$stage" "LD_LIBRARY_PATH=$stage/luajit/lib"
stage_done
cat > "$stage/conf/nginx.conf" <<CONF
user www www;
worker_processes auto;
pid /www/server/nginx/logs/nginx.pid;
events { worker_connections 4096; }
http {
    lua_package_path "$prefix/luajit/share/lua/5.1/?.lua;;";
    lua_package_cpath "$prefix/luajit/lib/lua/5.1/?.so;;";
    include mime.types;
    default_type application/octet-stream;
    sendfile on;
    keepalive_timeout 60;
    gzip on;
    gzip_min_length 1k;
    gzip_comp_level 2;
    client_max_body_size 50m;
    server_names_hash_bucket_size 512;
    client_header_buffer_size 32k;
    include proxy.conf;
    server {
        listen 0.0.0.0:80 default_server;
        server_name _;
        root /www/server/nginx/html;
        index index.html;
    }
    include /www/server/panel/vhost/nginx/*.conf;
}
CONF
# PHP may already have created conf/ without nginx.conf or fastcgi.conf.
# Overlay the old tree on the staged defaults, never replace the whole tree.
conf=$stage/conf
if [[ -d $prefix/conf ]]; then cp -a "$prefix/conf/." "$conf/"; fi
if [[ ! -s $conf/proxy.conf ]]; then
    cat > "$conf/proxy.conf" <<'PROXY'
client_body_buffer_size 512k;
proxy_connect_timeout 60s;
proxy_read_timeout 60s;
proxy_send_timeout 60s;
proxy_buffer_size 16k;
proxy_buffers 8 16k;
proxy_busy_buffers_size 32k;
PROXY
fi
nginx_pathinfo "$conf"
for php in "$S"/php/[0-9][0-9]; do
    if [[ -f $php/bin/php ]]; then nginx_php_files "$conf" "${php##*/}"; fi
done
# Upgrade the previous installer template without resetting tuned values.
"$PY" - "$conf/nginx.conf" "$prefix" <<'PYNG'
import re, sys
from pathlib import Path
path = Path(sys.argv[1])
if path.is_symlink() or path.parent.is_symlink():
    raise SystemExit('Refusing to edit symlinked nginx.conf')
original = body = path.read_text()
# Only touch directives directly inside http, not comments, strings or stream.
# Keep quoted semicolons and the user's existing search paths intact.
token = re.compile(r"""\#[^\n]*|"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|\$\{\w+\}|\\.|[{};]|[^\s{};'"#\\$]+|.""", re.S)
wanted = {'lua_package_path': sys.argv[2] + '/luajit/share/lua/5.1/?.lua',
          'lua_package_cpath': sys.argv[2] + '/luajit/lib/lua/5.1/?.so'}
depth = 0
start = None
words = []
edits = []
for match in token.finditer(body):
    part = match[0]
    if part.isspace() or part.startswith('#'):
        continue
    if part == '{':
        if depth == 0 and words and words[0][0] == 'http':
            start = match.end()
        depth += 1
    elif part == '}':
        depth -= 1
        if start is not None and depth == 0:
            break
    elif part == ';':
        if start is not None and depth == 1 and words and words[0][0] in wanted:
            name = words[0][0]
            entry = wanted.pop(name)
            if len(words) < 2:
                raise SystemExit('Missing value for ' + name)
            left, right = words[1].start(), words[-1].end()
            value = body[left:right]
            if value.startswith(("'", '"')):
                left += 1
                value = value[1:-1]
            if entry not in value.split(';'):
                if left == words[1].start():
                    # A bare argument must be quoted before adding a semicolon.
                    edits.append((left, '"%s;' % entry))
                    edits.append((right, '"'))
                else:
                    edits.append((left, entry + ';'))
    else:
        if depth == 0 or (start is not None and depth == 1):
            words.append(match)
        continue
    words = []
if start is None:
    raise SystemExit('Missing http block in nginx.conf')
for pos, text in reversed(edits):
    body = body[:pos] + text + body[pos:]
if wanted:
    lines = ['    %s "%s;;";' % (key, value) for key, value in wanted.items()]
    body = body[:start] + '\n' + '\n'.join(lines) + '\n' + body[start:]
active = re.sub(r'#[^\n]*', '', body)
if 'include /www/server/panel/vhost/nginx/*.conf;' in active:
    defaults = [('keepalive_timeout','60'), ('gzip','on'), ('gzip_min_length','1k'),
                ('gzip_comp_level','2'), ('server_names_hash_bucket_size','512'),
                ('client_header_buffer_size','32k'), ('client_max_body_size','50m')]
    add = ['    %s %s;' % (k,v) for k,v in defaults
           if not re.search(r'(?:^|[;{}])\s*'+k+r'\s+', active)]
    if not re.search(r'\binclude\s+(?:[^;]*/)?proxy\.conf\s*;|\bclient_body_buffer_size\s',active):
        add.append('    include proxy.conf;')
    if add:
        body = re.sub(r'(?m)^[ \t]*http\s*\{', lambda m: m[0]+'\n'+'\n'.join(add),body,count=1)
if body != original:
    path.write_text(body)
PYNG
status=$P/vhost/nginx/phpfpm_status.conf
mkdir -p "${status%/*}"
if [[ ! -s $status ]]; then
    cat > "$status" <<'STATUS'
server {
    listen 80;
    server_name 127.0.0.1;
    allow 127.0.0.1;
    deny all;
    location = /nginx_status {
        stub_status;
        access_log off;
    }
    location / { return 404; }
}
STATUS
elif grep -q 'stub_status' "$status" && grep -q 'allow 127.0.0.1;' "$status" && ! grep -q 'deny all;' "$status"; then
    # Restrict the old panel-generated location, not other custom locations.
    sed -i '/^[[:space:]]*location \/nginx_status {/a\        allow 127.0.0.1;\n        deny all;' "$status"
fi
publish html
check_luajit "$prefix"
env -u LD_LIBRARY_PATH "$prefix/sbin/nginx" -t
service_file "$prefix/logs/nginx.pid" "$prefix/sbin/nginx" HUP -c "$prefix/conf/nginx.conf"
finish
