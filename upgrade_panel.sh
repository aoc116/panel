#!/usr/bin/env bash
set -euo pipefail

# Open Panel 7.7 一键在线升级脚本
# https://github.com/aoc116/panel

readonly panel=/www/server/panel
readonly python="$panel/pyenv/bin/python"
readonly upgrade="$panel/class/panel_upgrade.py"

fail() {
    printf '错误：%s\n' "$1" >&2
    exit 1
}

# 参数检查
for arg in "$@"; do
    case "$arg" in
        -h|--help) ;;
        *)
            printf '未知参数：%s，请使用 --help 查看用法。\n' "$arg" >&2
            exit 2
            ;;
    esac
done

if (( $# > 0 )); then
    printf '%s\n' \
        '用法：bash upgrade_panel.sh [-h|--help]' \
        '不带参数时以 root 身份在线升级 Open Panel 7.7。' \
        '在线执行：curl -fsSL https://raw.githubusercontent.com/aoc116/panel/main/upgrade_panel.sh | bash'
    exit 0
fi

# 检查运行权限
(( EUID == 0 )) || fail '请使用 root 身份运行升级脚本。'

# 检查面板安装环境
[[ -d "$panel" && -x "$panel" && -f "$python" && -x "$python" ]] ||
    fail '未检测到已安装的 Open Panel，请改用 install_panel.sh 全新安装。'

# 检查在线升级模块
[[ -f "$upgrade" ]] ||
    fail '当前面板缺少在线升级模块，请先使用 install_panel.sh 迁移安装一次。'

# 检查离线模式
if [[ -e "$panel/data/not_network.pl" ]]; then
    fail '面板处于离线模式，请先执行 bash /www/server/panel/line.sh 切回在线模式后再升级。'
fi

# 调用面板内置升级程序，隔离管道标准输入
printf '%s\n' '正在检测并执行在线升级。数据与配置会保留，升级期间面板会短暂停服。'

if "$python" -EsB "$upgrade" --online < /dev/null; then
    printf '%s\n' 'Open Panel 在线升级成功。'
else
    status=$?
    printf 'Open Panel 在线升级失败（退出码 %d），请查看上方错误信息。\n' "$status" >&2
    exit "$status"
fi
