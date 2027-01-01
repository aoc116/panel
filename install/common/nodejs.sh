#!/usr/bin/env bash
set -Eeuo pipefail
source "${PANEL_WORK:?}/lib.sh"
umask 022
name=nodejs
[[ $# == 2 && $1 =~ ^(install|update|uninstall)$ && $2 =~ ^(1|1\.6|22|22\.24\.0)$ ]] || die "不支持的 $name 操作或版本"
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
exec /bin/bash /www/server/panel/install/install_soft.sh 0 "$1" nodejs 1.6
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

root=$S/nodejs
v=v22.24.0
dest=$root/$v
no_links "$root" "$dest" "$root/default" "$profile"
if [[ $1 == uninstall ]]; then
    for tool in node npm npx corepack; do
        if managed_link "$bin/$tool" "$root"; then rm -f -- "$bin/$tool"; fi
    done
    rm -f -- "$profile"
    rm -rf -- "$plugin"
    echo "已保留 $root 及全部全局包"
    exit 0
fi
case $(uname -m) in
    x86_64) arch=x64; sha=d97f6cf3dcda8aac8401ffc168b0e6b6debb387a10816752e40e4bc88de33fa2 ;;
    aarch64|arm64) arch=arm64; sha=2c80687029b236cb3db838be270e061391b6cee0bf32ac9aa303a3f15c405152 ;;
    *) die '仅支持 x64/arm64' ;;
esac
mkdir -p "$root" "$bin" /etc/profile.d
chmod 0755 "$root"
for tool in node npm npx corepack; do
    if [[ -e $bin/$tool || -L $bin/$tool ]]; then
        managed_link "$bin/$tool" "$root" || die "保留已有命令 $bin/$tool，请先处理冲突"
    fi
done
tmp=$(mktemp -d "$root/.node-stage.XXXXXXXX")
stage=
trap 'rm -rf -- "$tmp"; if [[ -n $stage ]]; then rm -rf -- "$stage"; fi' EXIT
fetch_asset nodejs-1.6.zip e0c7bfb320d8a722f2e315da34c1e341c96218511e89e2eaa97806dd5007ae71 "$tmp/plugin.zip"
unpack_plugin "$tmp/plugin.zip"
tree=node-$v-linux-$arch
fetch_asset "$tree.tar.xz" "$sha" "$tmp/node.tar.xz"
"$PY" - "$tmp/node.tar.xz" <<'PY'
import lzma, shutil, subprocess, sys
with lzma.open(sys.argv[1]) as src, subprocess.Popen(
        ['tar','--no-same-owner','-xf','-','-C',sys.argv[1].rsplit('/',1)[0]], stdin=subprocess.PIPE) as proc:
    with proc.stdin:
        shutil.copyfileobj(src, proc.stdin)
    if proc.wait():
        raise SystemExit('Node.js 解压失败')
PY
check_node() {
    local path=$1
    [[ $("$path/bin/node" -v) == "$v" ]] || die 'Node.js 版本自检失败'
    PATH="$path/bin:$PATH" "$path/bin/npm" -v
    [[ -x $path/bin/npx && -x $path/bin/corepack ]] || die 'Node.js 工具不完整'
}
check_node "$tmp/$tree"
# An existing tree can contain arbitrary globally installed packages and launchers.
if [[ ! -e $dest ]]; then mv -T "$tmp/$tree" "$dest"; fi
chmod 0755 "$dest" "$dest/bin"
check_node "$dest"
npm_version=$(PATH="$dest/bin:$PATH" "$dest/bin/npm" -v)
v8=$("$dest/bin/node" -p 'process.versions.v8')
"$PY" - "$stage" "$root" "$v" "$npm_version" "$v8" <<'PY'
import ast, json, re, sys
from pathlib import Path
stage, root = map(Path, sys.argv[1:3])
v, npm, v8 = sys.argv[3:]
listing = stage / 'version_list.json'
rows = json.loads(listing.read_bytes())
rows = [x for x in rows if x['version'] != v]
known = {x['version'] for x in rows}
for folder in root.glob('v*'):
    if (re.fullmatch(r'v\d+\.\d+\.\d+', folder.name) and folder.name not in known
            and folder.name != v and (folder / 'bin/node').is_file()):
        rows.insert(0, dict(version=folder.name, files=['linux-x64','linux-arm64'],
                            date='本机', lts=False, npm='', v8=''))
rows.insert(0, dict(version=v, files=['linux-x64','linux-arm64'],
                    date='离线镜像', lts='Jod', npm=npm, v8=v8))
listing.write_text(json.dumps(rows), encoding='utf8')

def registry(text):
    return text.replace('registry.npm.taobao.org','registry.npmmirror.com')
html = stage / 'index.html'
html.write_text(registry(html.read_text(encoding='utf8')).replace('淘宝源','npmmirror'), encoding='utf8')
main = stage / 'nodejs_main.py'
s = registry(main.read_text(encoding='utf8'))
s = re.sub(r'(?m)^(# Copyright .*?)\(https?://[^)]+\)', r'\1', s)
s = re.sub(r'(?m)^(# Author: [^<\n]+)<[^>]+>', r'\1', s)
s = s.replace(r'&& \. ', '&& . ').replace('import os,public', 'import re,subprocess,os,public')
s = s.replace("return public.readFile(self._registry_file)", """url = (public.readFile(self._registry_file) or '').strip()
        return url if re.fullmatch(r'https://[a-zA-Z0-9.-]+(?::[0-9]+)?/',url) else 'https://registry.npmjs.org/'""")
s = s.replace("registry = get['registry']", """registry = get['registry']
        if not re.fullmatch(r'https://[a-zA-Z0-9.-]+(?::[0-9]+)?/', registry):
            return self.return_data(False, '', error_msg='请使用 HTTPS registry')""")
s = s.replace("'.tar.gz'", "'.tar.xz'").replace('self._nodejs_path, 384','self._nodejs_path, 0o755')
s = s.replace('&> {}', '> {} 2>&1')
s = s.replace("uname.machine == 'aarch64'", "uname.machine in ('aarch64','arm64')")
s = s.replace('if os.path.exists(self._list_file): os.remove(self._list_file)',
              "if not isinstance(http_result, list) or not http_result: raise ValueError('index')")
a = s.index('        # 本地版本列表超过')
s = s[:a] + '        # 离线清单只在管理员手动刷新时联网。\n' + s[s.index('        is_http  =', a):]
s = s.replace("version = get['version']\n", """version = get['version']
        if not re.fullmatch(r'v\\d+\\.\\d+\\.\\d+',version):
            return self.return_data(False,'',error_msg='无效版本')
""")
a = s.index('        # 下载文件', s.index('    def install_nodejs'))
b = s.index('        # 修改当前版本', a)
s = s[:a] + r'''        import hashlib, tempfile, requests, lzma, shutil
        archive = 'node-{}-{}'.format(version, fname)
        url = self._node_url + '/' + version + '/'
        re_path = os.path.join(self._nodejs_path, version)
        if os.path.lexists(re_path):
            return self.return_data(False,'',error_msg='已有同名目录，请先检查')
        with tempfile.TemporaryDirectory(dir=self._nodejs_path) as tmp:
            sums = requests.get(url + 'SHASUMS256.txt', timeout=30)
            sums.raise_for_status()
            digest = hashlib.sha256()
            saved = os.path.join(tmp, archive)
            with requests.get(url + archive, timeout=120, stream=True) as res, open(saved,'wb') as out:
                res.raise_for_status()
                for part in res.iter_content(131072):
                    digest.update(part)
                    out.write(part)
            if not any(line.split() == [digest.hexdigest(), archive] for line in sums.text.splitlines()):
                return self.return_data(False,'',error_msg='SHA256 校验失败')
            with lzma.open(saved) as src, subprocess.Popen(
                    ['tar','--no-same-owner','-xf','-','-C',tmp], stdin=subprocess.PIPE) as proc:
                with proc.stdin:
                    shutil.copyfileobj(src, proc.stdin)
                if proc.wait():
                    return self.return_data(False,'',error_msg='解压失败')
            os.rename(os.path.join(tmp, archive[:-7]), re_path)
            os.chmod(re_path, 0o755)

''' + s[b:]
s = s[:s.index('    def get_default_env(')] + r'''    def get_default_env(self, get):
        default = os.path.join(self._nodejs_path, 'default')
        v = (public.readFile(default) or '').strip()
        if not re.fullmatch(r'v\d+\.\d+\.\d+', v) or not os.path.isfile(self._nodejs_path+'/'+v+'/bin/node'):
            v = ''
        if not get:
            return v
        return self.return_data(bool(v), v, error_msg=None if v else '未设置默认版本')

    def set_default_env(self, get):
        v = get['version'] if get else '0'
        root = self._nodejs_path
        if v != '0' and (not re.fullmatch(r'v\d+\.\d+\.\d+',v)
                or not os.path.isfile(root+'/'+v+'/bin/node')):
            return self.return_data(False,'',error_msg='指定版本不存在')
        links = ['/usr/local/bin/'+x for x in ('node','npm','npx','corepack')]
        for link in links:
            if os.path.lexists(link) and not (os.path.islink(link) and os.path.realpath(link).startswith(root+'/')):
                return self.return_data(False,'',error_msg='命令冲突 '+link)
        for link in links:
            if os.path.islink(link):
                os.unlink(link)
            src = root+'/'+v+'/bin/'+os.path.basename(link)
            if v != '0' and os.path.isfile(src):
                os.symlink(src,link)
        profile = '/etc/profile.d/nodejs.sh'
        if v != '0':
            public.writeFile(profile, 'export PATH="'+root+'/'+v+'/bin:$PATH"\n')
        elif os.path.isfile(profile):
            os.remove(profile)
        public.writeFile(root+'/default', v if v != '0' else '')
        return self.return_data(True,'设置成功!')
'''
s = s.replace('if self.get_default_env(None) == version:',"if (public.readFile(self._nodejs_path+'/default') or '').strip() == version:")
ast.parse(s)
main.write_text(s, encoding='utf8')
PY
no_links "$plugin/registry.pl"
if [[ -f $plugin/registry.pl ]]; then
    sed 's/registry\.npm\.taobao\.org/registry.npmmirror.com/g' "$plugin/registry.pl" > "$stage/registry.pl"
fi
publish_plugin
printf '%s\n' "$v" > "$root/default"
for tool in node npm npx corepack; do ln -sfnT "$dest/bin/$tool" "$bin/$tool"; done
printf 'export PATH="%s/bin:$PATH"\n' "$dest" > "$profile"
chmod 0644 "$profile"
check_node "$dest"
