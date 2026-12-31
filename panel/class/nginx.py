#coding: utf-8

#------------------------------
# Nginx管理模块
#------------------------------
import public,os,re
os.chdir("/www/server/panel")

class nginx:
    setupPath = '/www/server'
    nginxconf = "%s/nginx/conf/nginx.conf" % (setupPath)
    proxyfile = "%s/nginx/conf/proxy.conf" % (setupPath)

    _settings = (
        ('worker_processes', 'auto', '处理进程,auto表示自动,数字表示进程数'),
        ('worker_connections', '4096', '最大并发链接数'),
        ('keepalive_timeout', '60', '连接超时时间'),
        ('gzip', 'on', '是否开启压缩传输'),
        ('gzip_min_length', '1k', '最小压缩文件'),
        ('gzip_comp_level', '2', '压缩率'),
        ('client_max_body_size', '50m', '最大上传文件'),
        ('server_names_hash_bucket_size', '512', '服务器名字的hash表大小'),
        ('client_header_buffer_size', '32k', '客户端请求头buffer大小'),
        ('client_body_buffer_size', '512k', '请求主体缓冲区'),
    )

    @staticmethod
    def _directive(key):
        return re.compile(r'(?m)(^|(?<=[;{}]))([ \t]*' + re.escape(key) +
                          r'[ \t]+)([a-zA-Z]+|[0-9]+)([kKmMgGs]?)(?=[ \t;])')

    def GetNginxValue(self):
        main = public.readFile(self.nginxconf) or ''
        proxy = public.readFile(self.proxyfile) or ''
        result = []
        for key, default, label in self._settings:
            match = self._directive(key).search(main)
            if not match and key == 'client_body_buffer_size':
                match = self._directive(key).search(proxy)
            value = match[3] + match[4] if match else default
            unit = value[-1:].upper() if value[-1:] in 'kKmMgG' else ''
            if unit:
                label = unit + 'B，' + label
                value = value[:-1]
            elif key == 'keepalive_timeout':
                value = value.rstrip('s')
            result.append(dict(name=key, value=value, unit=unit, ps=label))
        return result

    def SetNginxValue(self, get):
        original = public.readFile(self.nginxconf)
        if not original:
            return public.returnMsg(False, '无法读取 nginx.conf')
        previous = public.readFile(self.proxyfile)
        main, proxy = original, previous or ''
        for key, default, _ in self._settings:
            if key not in vars(get):
                continue
            value = str(vars(get)[key])
            pattern = {'gzip': 'on|off', 'worker_processes': 'auto|[0-9]+'}.get(key, '[0-9]+')
            if not re.fullmatch(pattern, value):
                return public.returnMsg(False, '参数值错误: ' + key)
            directive = self._directive(key)
            if directive.search(main):
                main = directive.sub(lambda m: m[2] + value + m[4], main, count=1)
                continue
            unit = default[-1] if default[-1] in 'kmg' else ''
            line = key + ' ' + value + unit + ';'
            if key == 'client_body_buffer_size':
                if directive.search(proxy):
                    proxy = directive.sub(lambda m: m[2] + value + m[4], proxy, count=1)
                else:
                    proxy = proxy.rstrip() + '\n' + line + '\n'
                if re.search(r'(?m)^\s*include\s+(?:[^;\n]*/)?proxy\.conf\s*;', main):
                    continue
                line = 'include proxy.conf;'
            if key == 'worker_processes':
                main = line + '\n' + main
            else:
                block = 'events' if key == 'worker_connections' else 'http'
                main, count = re.subn(r'(?m)^[ \t]*' + block + r'\s*\{',
                                      lambda m: m[0] + '\n    ' + line, main, count=1)
                if not count:
                    return public.returnMsg(False, '缺少配置段: ' + block)
        try:
            if proxy != (previous or '') and public.writeFile(self.proxyfile, proxy) is False:
                raise OSError('无法写入 proxy.conf')
            if main != original and public.writeFile(self.nginxconf, main) is False:
                raise OSError('无法写入 nginx.conf')
            result = public.checkWebConfig()
            if result is not True:
                raise ValueError(str(result))
        except (OSError, ValueError) as exc:
            if main != original:
                public.writeFile(self.nginxconf, original)
            if previous is not False and previous is not None and proxy != previous:
                public.writeFile(self.proxyfile, previous)
            return public.returnMsg(False, '配置出错: ' + str(exc))
        public.serviceReload()
        return public.returnMsg(True, '设置成功')
