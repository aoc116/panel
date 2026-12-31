#coding: utf-8
import os, re, sys, time
import shutil
import sqlite3
import subprocess
from contextlib import closing

# The installer runs this file with -I before Flask is started.
if __name__ != '__main__':
    import public, firewalld


def _port(value):
    match = re.fullmatch(r'([0-9]{1,5})(?:[:-]([0-9]{1,5}))?', str(value).strip())
    if not match:
        return None
    lo = int(match[1])
    hi = int(match[2] or lo)
    if 1 <= lo <= hi <= 65535:
        return str(lo) if lo == hi else '{}:{}'.format(lo, hi)


def _essential(panel_port=None):
    ports = {}
    try:
        with open('/etc/ssh/sshd_config', errors='replace') as config:
            for line in config:
                match = re.fullmatch(r'\s*Port(?:\s+|\s*=\s*)([0-9]+)\s*', line.split('#', 1)[0], re.I)
                if match and _port(match[1]):
                    ports[_port(match[1])] = 'SSH远程服务'
    except FileNotFoundError:
        pass
    if not ports:
        ports['22'] = 'SSH远程服务'
    if panel_port is None:
        with open('data/port.pl') as f:
            panel_port = f.read().strip()
    port = _port(panel_port)
    if not port or ':' in port:
        raise ValueError('无效的面板端口')
    ports.setdefault(port, '面板默认端口')
    ports.setdefault('80', '网站默认端口')
    ports.setdefault('443', 'HTTPS默认端口')
    return ports


def _register(ports):
    # Serialize read/insert without holding a database lock over firewall commands.
    with closing(sqlite3.connect('file:data/default.db?mode=rw', uri=True)) as db, db:
        db.execute('BEGIN IMMEDIATE')
        saved = {_port(row[0]) for row in db.execute('SELECT port FROM firewall')}
        saved.discard(None)
        for port, note in ports.items():
            if port not in saved:
                db.execute('INSERT INTO firewall (port, ps, addtime) VALUES (?, ?, ?)',
                           (port, note, time.strftime('%Y-%m-%d %X')))
        return saved


def _run(*args, allowed=(0,)):
    result = subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                            env=dict(os.environ, LC_ALL='C'), timeout=60,
                            encoding='utf-8', errors='replace')
    if result.returncode not in allowed:
        raise RuntimeError('{}: {}'.format(' '.join(args), result.stdout.strip() or result.returncode))
    return result


def _firewalld_active():
    return (shutil.which('firewall-cmd') and
              _run('firewall-cmd', '--state', allowed=(0, 1, 252)).returncode == 0)


def _firewalld_rules(rules, running_required=False):
    active = _firewalld_active()
    if running_required and not active:
        raise RuntimeError('firewalld 未运行')
    cmd = 'firewall-cmd' if active else 'firewall-offline-cmd'
    permanent = [cmd] + (['--permanent'] if active else []) + ['--zone=public']
    wanted = {rule.replace(':', '-') for rule in rules}
    saved = set(_run(*permanent, '--list-ports').stdout.split())
    for rule in sorted(wanted - saved):
        _run(*permanent, '--add-port=' + rule)
    if active:
        runtime = ['firewall-cmd', '--zone=public', '--list-ports']
        if wanted - saved or wanted - set(_run(*runtime).stdout.split()):
            _run('firewall-cmd', '--reload')
            if wanted - set(_run(*runtime).stdout.split()):
                raise RuntimeError('public 区域端口未生效')


def _ufw_rules(rules):
    status = _run('ufw', 'status', allowed=(0, 1)).stdout
    active = bool(re.search(r'^Status: active\s*$', status, re.M))
    changed = False
    for rule in rules:
        output = _run('ufw', 'allow', rule).stdout
        if 'Skipping adding existing rule' not in output or not re.search(
                r'^' + re.escape(rule) + r'\s+ALLOW\b', status, re.M):
            changed = True
    if active and changed:
        _run('ufw', 'reload')


def _iptables_rules(rules):
    changed = False
    for rule in rules:
        port, proto = rule.split('/')
        args = ['INPUT', '-p', proto, '-m', 'state', '--state', 'NEW',
                '-m', proto, '--dport', port, '-j', 'ACCEPT']
        if _run('iptables', '-w', '5', '-C', *args, allowed=(0, 1)).returncode:
            _run('iptables', '-w', '5', '-I', *args)
            changed = True
    if changed and os.access('/etc/init.d/iptables', os.X_OK):
        _run('/etc/init.d/iptables', 'save')


class firewalls:
    __isFirewalld = False
    __isUfw = False
    __Obj = None
    
    def __init__(self):
        if shutil.which('firewall-cmd') or shutil.which('firewall-offline-cmd'): self.__isFirewalld = True
        if shutil.which('ufw'): self.__isUfw = True
        if self.__isFirewalld:
            try:
                self.__Obj = firewalld.firewalld()
                self.GetList()
            except:
                pass
        
    
    #获取服务端列表
    def GetList(self):
        try:
            data = {}
            data['ports'] = self.__Obj.GetAcceptPortList()
            addtime = time.strftime('%Y-%m-%d %X',time.localtime())
            for i in range(len(data['ports'])):
                # Legacy database rows have no protocol field and replay as TCP.
                if data['ports'][i].get('protocol') != 'tcp':
                    continue
                tmp = self.CheckDbExists(data['ports'][i]['port'])
                if not tmp: public.M('firewall').add('port,ps,addtime',(data['ports'][i]['port'],'',addtime))
                          
            data['iplist'] = self.__Obj.GetDropAddressList()
            for i in range(len(data['iplist'])):
                try:
                    tmp = self.CheckDbExists(data['iplist'][i]['address'])
                    if not tmp: public.M('firewall').add('port,ps,addtime',(data['iplist'][i]['address'],'',addtime))
                except:
                    pass
        except:
            pass
    
    #检查数据库是否存在
    def CheckDbExists(self,port):
        data = public.M('firewall').field('id,port,ps,addtime').select()
        for dt in data:
            if dt['port'] == port: return dt
        return False
        
    #重载防火墙配置
    def FirewallReload(self):
        if self.__isUfw:
            public.ExecShell('/usr/sbin/ufw reload')
            return
        if self.__isFirewalld:
            public.ExecShell('firewall-cmd --reload')
        else:
            public.ExecShell('/etc/init.d/iptables save')
            public.ExecShell('/etc/init.d/iptables restart')

    #取防火墙状态
    def CheckFirewallStatus(self):
        if self.__isUfw:
            return 1

        if self.__isFirewalld:
            res = public.ExecShell("systemctl status firewalld")[0]
            if res.find('active (running)') != -1: return 1
            if res.find('disabled') != -1: return -1
            if res.find('inactive (dead)') != -1: return 0
        else:
            return 1
        
    #添加屏蔽IP
    def AddDropAddress(self,get):
        import time
        import re
        ip_format = get.port.split('/')[0]
        if not public.check_ip(ip_format): return public.returnMsg(False,'FIREWALL_IP_FORMAT')
        if ip_format in  ['0.0.0.0','127.0.0.0',"::1"]: return public.returnMsg(False,'请不要花样作死!')
        address = get.port
        if public.M('firewall').where("port=?",(address,)).count() > 0: return public.returnMsg(False,'FIREWALL_IP_EXISTS')
        if self.__isUfw:
            public.ExecShell('ufw insert 1 deny from ' + address + ' to any')
        else:
            if self.__isFirewalld:
                #self.__Obj.AddDropAddress(address)
                if public.is_ipv6(ip_format):
                    public.ExecShell('firewall-cmd --permanent --add-rich-rule=\'rule family=ipv6 source address="'+ address +'" drop\'')
                else:
                    public.ExecShell('firewall-cmd --permanent --add-rich-rule=\'rule family=ipv4 source address="'+ address +'" drop\'')
            else:
                if public.is_ipv6(ip_format): return public.returnMsg(False,'FIREWALL_IP_FORMAT')
                public.ExecShell('iptables -I INPUT -s '+address+' -j DROP')
        
        public.WriteLog("TYPE_FIREWALL", 'FIREWALL_DROP_IP',(address,))
        addtime = time.strftime('%Y-%m-%d %X',time.localtime())
        public.M('firewall').add('port,ps,addtime',(address,get.ps,addtime))
        self.FirewallReload()
        return public.returnMsg(True,'ADD_SUCCESS')
    
    
    #删除IP屏蔽
    def DelDropAddress(self,get):
        address = get.port
        id = get.id
        ip_format = get.port.split('/')[0]
        if self.__isUfw:
            public.ExecShell('ufw delete deny from ' + address + ' to any')
        else:
            if self.__isFirewalld:
                #self.__Obj.DelDropAddress(address)
                if public.is_ipv6(ip_format):
                    public.ExecShell('firewall-cmd --permanent --remove-rich-rule=\'rule family=ipv6 source address="'+ address +'" drop\'')
                else:
                    public.ExecShell('firewall-cmd --permanent --remove-rich-rule=\'rule family=ipv4 source address="'+ address +'" drop\'')
            else:
                public.ExecShell('iptables -D INPUT -s '+address+' -j DROP')
        
        public.WriteLog("TYPE_FIREWALL",'FIREWALL_ACCEPT_IP',(address,))
        public.M('firewall').where("id=?",(id,)).delete()
        
        self.FirewallReload()
        return public.returnMsg(True,'DEL_SUCCESS')
    
    
    @staticmethod
    def sync_essential_ports(extra=None, panel_port=None, backend=None, running=False,
                             seed_only=False, udp=False):
        errors = []
        ports = _essential(panel_port)
        if extra:
            port, note = extra
            port = _port(port)
            if not port:
                raise ValueError('无效端口')
        try:
            saved = _register(ports)
            if panel_port is None:
                for item in sorted(saved):
                    ports.setdefault(item, '')
        except sqlite3.Error as exc:
            errors.append('firewall 数据库: ' + str(exc))
        # A failed change must not queue a new port for a later job to open.
        if extra:
            ports.setdefault(port, note)
        if not seed_only:
            rules = [p + '/tcp' for p in ports]
            if extra and udp and port not in ('80', '443', '8888', '888', '39000:40000', '21', '22'):
                rules.append(port + '/udp')
            handlers = []
            if backend == 'firewalld' or shutil.which('firewall-cmd') or shutil.which('firewall-offline-cmd'):
                handlers.append(lambda: _firewalld_rules(rules, running))
            if not backend and shutil.which('ufw'):
                handlers.append(lambda: _ufw_rules(rules))
            if not handlers and shutil.which('iptables'):
                handlers.append(lambda: _iptables_rules(rules))
            if not handlers:
                errors.append('未检测到可用的防火墙工具')
            for apply_rules in handlers:
                try:
                    apply_rules()
                except (OSError, RuntimeError, subprocess.TimeoutExpired) as exc:
                    errors.append(str(exc))
        if errors:
            raise RuntimeError('；'.join(errors))
        if extra:
            try:
                _register({port: note})
            except sqlite3.Error as exc:
                raise RuntimeError('firewall 数据库: ' + str(exc)) from exc
        return True

    def AddAcceptPort(self, get, tcp_only=False):
        port = _port(get.port)
        if not port:
            return public.returnMsg(False, 'PORT_CHECK_RANGE')
        try:
            self.sync_essential_ports(extra=(port, get.ps), udp=not tcp_only)
        except (OSError, ValueError, RuntimeError) as exc:
            return public.returnMsg(False, '端口同步失败: ' + str(exc))
        public.WriteLog('TYPE_FIREWALL', 'FIREWALL_ACCEPT_PORT', (port,))
        return public.returnMsg(True, 'ADD_SUCCESS')

    def AddAcceptPortAll(self, port, ps):
        if not _port(port):
            return False
        return self.sync_essential_ports(extra=(port, ps), udp=True)

    #删除放行端口
    def DelAcceptPort(self,get):
        port = get.port
        id = get.id
        try:
            if _port(port) in _essential(): return public.returnMsg(False,'FIREWALL_PORT_PANEL')
            if not _port(port):
                return public.returnMsg(False, 'PORT_CHECK_RANGE')
            port = _port(port)
            if self.__isUfw:
                public.ExecShell('ufw delete allow ' + port + '/tcp')
                public.ExecShell('ufw delete allow ' + port + '/udp')
            else:
                if self.__isFirewalld:
                    port = port.replace(':', '-')
                    if not _firewalld_active():
                        for proto in ('tcp', 'udp'):
                            spec = port + '/' + proto
                            cmd = ['firewall-offline-cmd', '--zone=public']
                            if spec in _run(*cmd, '--list-ports').stdout.split():
                                _run(*cmd, '--remove-port=' + spec)
                        public.M('firewall').where("id=?",(id,)).delete()
                        return public.returnMsg(True,'DEL_SUCCESS')
                    public.ExecShell('firewall-cmd --permanent --zone=public --remove-port='+port+'/tcp')
                    public.ExecShell('firewall-cmd --permanent --zone=public --remove-port='+port+'/udp')
                else:
                    public.ExecShell('iptables -D INPUT -p tcp -m state --state NEW -m tcp --dport '+port+' -j ACCEPT')
                    public.ExecShell('iptables -D INPUT -p tcp -m state --state NEW -m udp --dport '+port+' -j ACCEPT')
            public.WriteLog("TYPE_FIREWALL", 'FIREWALL_DROP_PORT',(port,))
            public.M('firewall').where("id=?",(id,)).delete()
            
            self.FirewallReload()
            return public.returnMsg(True,'DEL_SUCCESS')
        except:
            return public.returnMsg(False,'DEL_ERROR')
    
    #设置远程端口状态
    def SetSshStatus(self,get):
        version = public.readFile('/etc/redhat-release')
        if int(get['status'])==1:
            msg = public.getMsg('FIREWALL_SSH_STOP')
            act = 'stop'
        else:
            msg = public.getMsg('FIREWALL_SSH_START')
            act = 'start'
        
        if not os.path.exists('/etc/redhat-release'):
            public.ExecShell('service ssh ' + act)
        elif version.find(' 7.') != -1 or version.find(' 8.') != -1 or version.find('Fedora') != -1:
            public.ExecShell("systemctl "+act+" sshd.service")
        else:
            public.ExecShell("/etc/init.d/sshd "+act)
        
        public.WriteLog("TYPE_FIREWALL", msg)
        return public.returnMsg(True,'SUCCESS')

        
    
    
    #设置ping
    def SetPing(self,get):
        if get.status == '1':
            get.status = '0'
        else:
            get.status = '1'
        filename = '/etc/sysctl.conf'
        conf = public.readFile(filename)
        if conf.find('net.ipv4.icmp_echo') != -1:
            rep = r"net\.ipv4\.icmp_echo.*"
            conf = re.sub(rep,'net.ipv4.icmp_echo_ignore_all='+get.status,conf)
        else:
            conf += "\nnet.ipv4.icmp_echo_ignore_all="+get.status
            
        
        public.writeFile(filename,conf)
        public.ExecShell('sysctl -p')
        return public.returnMsg(True,'SUCCESS') 
        
    
    
    #改远程端口
    def SetSshPort(self,get):
        port = get.port
        if int(port) < 22 or int(port) > 65535: return public.returnMsg(False,'FIREWALL_SSH_PORT_ERR')
        ports = ['21','25','80','443','8080','888','8888']
        if port in ports: return public.returnMsg(False,'请不要使用常用程序的默认端口!')
        file = '/etc/ssh/sshd_config'
        conf = public.readFile(file)
        
        rep = r"#*Port\s+([0-9]+)\s*\n"
        conf = re.sub(rep, "Port "+port+"\n", conf)
        public.writeFile(file,conf)
        
        if self.__isFirewalld:
            public.ExecShell('firewall-cmd --permanent --zone=public --add-port='+port+'/tcp')
            public.ExecShell('setenforce 0')
            public.ExecShell('sed -i "s#SELINUX=enforcing#SELINUX=disabled#" /etc/selinux/config')
            public.ExecShell("systemctl restart sshd.service")
        elif self.__isUfw:
            public.ExecShell('ufw allow ' + port + '/tcp')
            public.ExecShell("service ssh restart")
        else:
            public.ExecShell('iptables -I INPUT -p tcp -m state --state NEW -m tcp --dport '+port+' -j ACCEPT')
            public.ExecShell("/etc/init.d/sshd restart")
        
        self.FirewallReload()
        public.M('firewall').where("ps=? or ps=? or port=?",('SSH远程管理服务','SSH远程服务',port)).delete()
        public.M('firewall').add('port,ps,addtime',(port,'SSH远程服务',time.strftime('%Y-%m-%d %X',time.localtime())))
        public.WriteLog("TYPE_FIREWALL", "FIREWALL_SSH_PORT",(port,))
        return public.returnMsg(True,'EDIT_SUCCESS') 
    
    #取SSH信息
    def GetSshInfo(self,get):
        port = public.get_ssh_port()

        pid_file = '/run/sshd.pid'
        if os.path.exists(pid_file):
            pid = int(public.readFile(pid_file))
            status = public.pid_exists(pid)
        else:
            import system
            panelsys = system.system()
            
            version = panelsys.GetSystemVersion()
            if os.path.exists('/usr/bin/apt-get'):
                if os.path.exists('/etc/init.d/sshd'):
                    status = public.ExecShell("service sshd status | grep -P '(dead|stop)'|grep -v grep")
                else:
                    status = public.ExecShell("service ssh status | grep -P '(dead|stop)'|grep -v grep")
            else:
                if version.find(' 7.') != -1 or version.find(' 8.') != -1 or version.find('Fedora') != -1:
                    status = public.ExecShell("systemctl status sshd.service | grep 'dead'|grep -v grep")
                else:
                    status = public.ExecShell("/etc/init.d/sshd status | grep -e 'stopped' -e '已停'|grep -v grep")
            
    #       return status;
            if len(status[0]) > 3:
                status = False
            else:
                status = True
        isPing = True
        try:
            file = '/etc/sysctl.conf'
            conf = public.readFile(file)
            rep = r"#*net\.ipv4\.icmp_echo_ignore_all\s*=\s*([0-9]+)"
            tmp = re.search(rep,conf).groups(0)[0]
            if tmp == '1': isPing = False
        except:
            isPing = True
        
        data = {}
        data['port'] = port
        data['status'] = status
        data['ping'] = isPing
        return data


if __name__ == '__main__':
    if len(sys.argv) != 3 or sys.argv[1] not in ('--seed', '--install'):
        sys.exit(2)
    try:
        firewalls.sync_essential_ports(panel_port=sys.argv[2], seed_only=sys.argv[1] == '--seed')
    except Exception as exc:
        sys.exit(str(exc))
