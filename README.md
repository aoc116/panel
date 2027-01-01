# Open Panel 7.7（开源魔改修复版）

基于宝塔 Linux 面板 7.7 开源版修改的服务器管理面板。本仓库提供统一安装脚本、修复后的完整面板源码，以及开源运行环境（PHP、MySQL/MariaDB、Nginx 等）的版本清单与离线转存方案。不包含任何商业插件。

## 一键安装

先查看识别到的系统和将使用的 Python（只检测，不安装）：

```bash
set -o pipefail
curl -fsSL https://raw.githubusercontent.com/aoc116/panel/main/install_panel.sh | bash -s -- --plan
```

安装或重装（已有面板会短暂停服，请先备份）：

```bash
curl -fsSL https://raw.githubusercontent.com/aoc116/panel/main/install_panel.sh | bash
```

在线升级（保留网站、数据库、SSL 证书与面板配置，升级期间短暂停服，失败自动回滚）：

```bash
curl -fsSL https://raw.githubusercontent.com/aoc116/panel/main/upgrade_panel.sh | bash
```

建议先下载并核对安装脚本再执行。可用 `PANEL_SHA256=<panel6.zip 的 SHA256>` 校验安装包。

## 支持的操作系统

| 系统 | 状态 |
|---|---|
| CentOS 8 / CentOS Stream 8 | 支持 |
| CentOS Stream 9 / Rocky Linux 9 / AlmaLinux 9 / RHEL 9 | 支持 |
| Rocky Linux 8 / AlmaLinux 8 / RHEL 8 | 支持 |
| Debian 12 / Debian 13 | 支持 |
| Ubuntu 22.04 / Ubuntu 24.04 / 24.10 | 支持 |
| CentOS 7 / Debian 11 / Ubuntu 20.04 | 保留兼容 |

面板运行环境使用 Python 3.7–3.12。Debian 13 默认只有 Python 3.13，安装器会自动准备独立的 CPython 3.12（python-build-standalone，固定 SHA256 校验），不改动系统 Python。

## 仓库结构

| 路径 | 说明 |
|---|---|
| `install_panel.sh` | 统一安装脚本 |
| `upgrade_panel.sh` | 一键在线升级脚本（调用内置 `panel_upgrade.py --online`） |
| `install/` | 安装所需公共脚本、依赖清单、启动脚本和 `install/src/panel6.zip`（全新安装使用的完整面板） |
| `panel/` | 修复后的面板源码，便于浏览和审计 |
| `plugin.json` | 软件商店运行环境版本列表（PHP、MySQL/MariaDB、Nginx/Tengine 的最新上游版本） |
| `version.json`、`packages/` | 面板在线更新清单与模块增量包 |
| `runtimes/` | 开源运行环境上游版本清单与转存脚本 |
| `.github/workflows/mirror-runtimes.yml` | 自动把运行环境离线包转存到 GitHub Releases 的工作流 |

## 转存开源运行环境离线包

1. 打开 [Mirror open-source runtimes](https://github.com/aoc116/panel/actions/workflows/mirror-runtimes.yml)。
2. 点击 **Run workflow**，分支选择 `main`，运行环境选择 `all` 或单个软件。
3. 工作流会从官方上游下载压缩包，校验后上传到本仓库的 Release [runtimes-2026.12](https://github.com/aoc116/panel/releases/tag/runtimes-2026.12)，并附带 SHA256 校验文件。

版本清单见 [runtimes/README.md](runtimes/README.md)。
