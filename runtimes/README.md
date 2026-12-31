# 开源运行环境镜像

此目录收录截至 **2026-12-30** 整理的 **16 种开源运行环境，共 84 个版本**。完整清单见 [runtimes_latest.json](runtimes_latest.json)。不包含面板插件、商业插件、私钥或数据库。

清单中的下载地址先通过 HTTP HEAD 或单字节 GET 请求检查了可访问性；其中 21 个版本附有上游公布的 SHA-256。完整压缩包的下载、归档检查和上传由下面的工作流完成。部分历史版本已停止维护，仅用于兼容旧环境。

## 离线包与 GitHub Releases

- 目标 Release：[runtimes-2026.12](https://github.com/aoc116/panel/releases/tag/runtimes-2026.12)。首次运行工作流时创建；在此之前，GitHub 上尚未保存这些离线包。
- 运行方式：打开 [Mirror open-source runtimes](https://github.com/aoc116/panel/actions/workflows/mirror-runtimes.yml)，选择 **Run workflow**，分支选择 `main`，再选择全部或单个运行环境。
- 工作流使用内置 `GITHUB_TOKEN`，不需要额外密钥。主下载地址失败时会尝试清单中的备用上游地址。Docker 的备用地址是源码而非静态二进制包，因此工作流只保存 Docker 主地址中的二进制包。
- 文件按原样保存，命名为 `<运行环境>-<版本>.tar.gz`（或保留 `.tgz` 等原扩展名），例如 `php-8.5.14.tar.gz`、`nginx-1.30.9.tar.gz`。
- 每个压缩包附带 `<文件名>.mirror.json`，记录上游地址、大小和 SHA-256。整个 Release 的 `SHA256SUMS` 可用于校验已上传文件。
- GitHub Release 单个附件必须小于 2 GiB。超过限制的压缩包会拆分为 `.part001`、`.part002` 等，合并分卷即可还原原压缩包。
- 失败的单个项目不会阻止其他项目上传；运行结束时会将失败项标为错误。重新运行会校验并跳过已完成的文件，不会覆盖内容不同的已有压缩包。

本目录主要保存源码压缩包，不包含操作系统依赖或编译工具链。Docker 和 Tomcat 的对应条目为上游分发包；PM2 的 npm 包不包含其全部依赖。各软件保留其原始许可证。

下载 Release 中的全部压缩包后，可在同一目录执行：`sha256sum -c SHA256SUMS`。如果只下载了部分文件：`sha256sum -c --ignore-missing SHA256SUMS`。

本地检查清单：`python3 runtimes/mirror_runtimes.py --check`。

许可证说明：Redis 7.2 及更早版本使用 BSD-3-Clause；Redis 7.4 未收录；Redis 8 起可选择 AGPLv3。MongoDB 因 SSPL 许可证未收录。

## 版本列表

### PHP（17 个版本）

许可证：PHP License。工作流运行环境标识：`php`。

| 版本 | 类型 | 上游下载地址 | 大小 | 上游 SHA-256 |
| --- | --- | --- | ---: | --- |
| 5.2.17 | end-of-life | <https://museum.php.net/php5/php-5.2.17.tar.gz> | 11.3 MiB | 未提供 |
| 5.3.29 | end-of-life | <https://www.php.net/distributions/php-5.3.29.tar.gz> | 14.3 MiB | 已记录 |
| 5.4.45 | end-of-life | <https://www.php.net/distributions/php-5.4.45.tar.gz> | 15.1 MiB | 已记录 |
| 5.5.38 | end-of-life | <https://www.php.net/distributions/php-5.5.38.tar.gz> | 17.0 MiB | 已记录 |
| 5.6.40 | end-of-life | <https://www.php.net/distributions/php-5.6.40.tar.gz> | 18.4 MiB | 已记录 |
| 7.0.33 | end-of-life | <https://www.php.net/distributions/php-7.0.33.tar.gz> | 17.9 MiB | 已记录 |
| 7.1.33 | end-of-life | <https://www.php.net/distributions/php-7.1.33.tar.gz> | 18.8 MiB | 已记录 |
| 7.2.34 | end-of-life | <https://www.php.net/distributions/php-7.2.34.tar.gz> | 19.0 MiB | 已记录 |
| 7.3.33 | end-of-life | <https://www.php.net/distributions/php-7.3.33.tar.gz> | 18.8 MiB | 已记录 |
| 7.4.33 | end-of-life | <https://www.php.net/distributions/php-7.4.33.tar.gz> | 16.1 MiB | 已记录 |
| 8.0.30 | end-of-life | <https://www.php.net/distributions/php-8.0.30.tar.gz> | 15.7 MiB | 已记录 |
| 8.1.34 | end-of-life | <https://www.php.net/distributions/php-8.1.34.tar.gz> | 19.0 MiB | 已记录 |
| 8.2.37 | supported | <https://www.php.net/distributions/php-8.2.37.tar.gz> | 18.5 MiB | 已记录 |
| 8.3.38 | supported | <https://www.php.net/distributions/php-8.3.38.tar.gz> | 19.2 MiB | 已记录 |
| 8.4.29 | supported | <https://www.php.net/distributions/php-8.4.29.tar.gz> | 21.8 MiB | 已记录 |
| 8.5.14 | supported | <https://www.php.net/distributions/php-8.5.14.tar.gz> | 23.5 MiB | 已记录 |
| 8.6.1 | supported | <https://www.php.net/distributions/php-8.6.1.tar.gz> | 24.3 MiB | 已记录 |

### MySQL Community Server（16 个版本）

许可证：GPL-2.0 (Community Edition)。工作流运行环境标识：`mysql`。

| 版本 | 类型 | 上游下载地址 | 大小 | 上游 SHA-256 |
| --- | --- | --- | ---: | --- |
| 5.1.73 | legacy | <https://cdn.mysql.com/Downloads/MySQL-5.1/mysql-5.1.73.tar.gz> | 22.9 MiB | 未提供 |
| 5.5.63 | legacy | <https://github.com/mysql/mysql-server/archive/refs/tags/mysql-5.5.63.tar.gz> | 未知 | 未提供 |
| 5.6.51 | legacy | <https://cdn.mysql.com/Downloads/MySQL-5.6/mysql-5.6.51.tar.gz> | 30.9 MiB | 未提供 |
| 5.7.44 | legacy | <https://cdn.mysql.com/Downloads/MySQL-5.7/mysql-5.7.44.tar.gz> | 53.9 MiB | 未提供 |
| 8.0.46 | legacy | <https://cdn.mysql.com/Downloads/MySQL-8.0/mysql-8.0.46.tar.gz> | 462.4 MiB | 未提供 |
| 8.4.13 | LTS | <https://cdn.mysql.com/Downloads/MySQL-8.4/mysql-8.4.13.tar.gz> | 457.1 MiB | 未提供 |
| 9.0.1 | innovation | <https://cdn.mysql.com/Downloads/MySQL-9.0/mysql-9.0.1.tar.gz> | 408.5 MiB | 未提供 |
| 9.1.2 | innovation | <https://github.com/mysql/mysql-server/archive/refs/tags/mysql-9.1.2.tar.gz> | 未知 | 未提供 |
| 9.2.2 | innovation | <https://github.com/mysql/mysql-server/archive/refs/tags/mysql-9.2.2.tar.gz> | 未知 | 未提供 |
| 9.3.2 | innovation | <https://github.com/mysql/mysql-server/archive/refs/tags/mysql-9.3.2.tar.gz> | 未知 | 未提供 |
| 9.4.2 | innovation | <https://github.com/mysql/mysql-server/archive/refs/tags/mysql-9.4.2.tar.gz> | 未知 | 未提供 |
| 9.5.2 | innovation | <https://github.com/mysql/mysql-server/archive/refs/tags/mysql-9.5.2.tar.gz> | 未知 | 未提供 |
| 9.6.1 | innovation | <https://github.com/mysql/mysql-server/archive/refs/tags/mysql-9.6.1.tar.gz> | 未知 | 未提供 |
| 9.7.4 | LTS | <https://cdn.mysql.com/Downloads/MySQL-9.7/mysql-9.7.4.tar.gz> | 409.6 MiB | 未提供 |
| 26.7.0 | innovation | <https://cdn.mysql.com/Downloads/MySQL-26.7/mysql-26.7.0.tar.gz> | 438.2 MiB | 未提供 |
| 26.10.0 | innovation | <https://cdn.mysql.com/Downloads/MySQL-26.10/mysql-26.10.0.tar.gz> | 441.1 MiB | 未提供 |

### MariaDB（12 个版本）

许可证：GPL-2.0。工作流运行环境标识：`mariadb`。

| 版本 | 类型 | 上游下载地址 | 大小 | 上游 SHA-256 |
| --- | --- | --- | ---: | --- |
| 13.1.2 | stable rolling | <https://downloads.mariadb.org/rest-api/mariadb/13.1.2/mariadb-13.1.2.tar.gz> | 221.6 MiB | 已记录 |
| 12.3.4 | LTS | <https://downloads.mariadb.org/rest-api/mariadb/12.3.4/mariadb-12.3.4.tar.gz> | 221.2 MiB | 已记录 |
| 11.8.10 | LTS | <https://downloads.mariadb.org/rest-api/mariadb/11.8.10/mariadb-11.8.10.tar.gz> | 220.0 MiB | 已记录 |
| 11.4.14 | LTS | <https://downloads.mariadb.org/rest-api/mariadb/11.4.14/mariadb-11.4.14.tar.gz> | 219.2 MiB | 已记录 |
| 10.11.20 | LTS | <https://downloads.mariadb.org/rest-api/mariadb/10.11.20/mariadb-10.11.20.tar.gz> | 117.6 MiB | 已记录 |
| 10.0.38 | end-of-life | <https://archive.mariadb.org/mariadb-10.0.38/source/mariadb-10.0.38.tar.gz> | 61.8 MiB | 未提供 |
| 10.1.48 | end-of-life | <https://archive.mariadb.org/mariadb-10.1.48/source/mariadb-10.1.48.tar.gz> | 60.8 MiB | 未提供 |
| 10.2.44 | end-of-life | <https://archive.mariadb.org/mariadb-10.2.44/source/mariadb-10.2.44.tar.gz> | 71.0 MiB | 未提供 |
| 10.3.39 | end-of-life | <https://archive.mariadb.org/mariadb-10.3.39/source/mariadb-10.3.39.tar.gz> | 71.0 MiB | 未提供 |
| 10.4.34 | end-of-life | <https://archive.mariadb.org/mariadb-10.4.34/source/mariadb-10.4.34.tar.gz> | 94.0 MiB | 未提供 |
| 10.5.29 | end-of-life | <https://archive.mariadb.org/mariadb-10.5.29/source/mariadb-10.5.29.tar.gz> | 112.3 MiB | 未提供 |
| 10.6.28 | end-of-life | <https://archive.mariadb.org/mariadb-10.6.28/source/mariadb-10.6.28.tar.gz> | 104.1 MiB | 未提供 |

### Nginx（4 个版本）

许可证：BSD-2-Clause。工作流运行环境标识：`nginx`。

| 版本 | 类型 | 上游下载地址 | 大小 | 上游 SHA-256 |
| --- | --- | --- | ---: | --- |
| 1.30.9 | stable | <https://nginx.org/download/nginx-1.30.9.tar.gz> | 1.3 MiB | 未提供 |
| 1.31.11 | mainline | <https://nginx.org/download/nginx-1.31.11.tar.gz> | 1.3 MiB | 未提供 |
| 1.20.2 | legacy | <https://nginx.org/download/nginx-1.20.2.tar.gz> | 1.0 MiB | 未提供 |
| 1.18.0 | legacy | <https://nginx.org/download/nginx-1.18.0.tar.gz> | 1.0 MiB | 未提供 |

### Apache HTTP Server（2 个版本）

许可证：Apache-2.0。工作流运行环境标识：`apache`。

| 版本 | 类型 | 上游下载地址 | 大小 | 上游 SHA-256 |
| --- | --- | --- | ---: | --- |
| 2.4.72 | stable | <https://downloads.apache.org/httpd/httpd-2.4.72.tar.gz> | 10.6 MiB | 未提供 |
| 2.2.34 | end-of-life | <https://archive.apache.org/dist/httpd/httpd-2.2.34.tar.gz> | 7.3 MiB | 未提供 |

### Redis（10 个版本）

许可证：Depends on version; see version_license。工作流运行环境标识：`redis`。

| 版本 | 类型 | 上游下载地址 | 大小 | 上游 SHA-256 |
| --- | --- | --- | ---: | --- |
| 8.12.2 | latest | <https://download.redis.io/releases/redis-8.12.2.tar.gz> | 23.2 MiB | 未提供 |
| 8.10.5 | maintained | <https://download.redis.io/releases/redis-8.10.5.tar.gz> | 20.7 MiB | 未提供 |
| 8.8.6 | maintained | <https://download.redis.io/releases/redis-8.8.6.tar.gz> | 4.3 MiB | 未提供 |
| 8.6.10 | end-of-life | <https://download.redis.io/releases/redis-8.6.10.tar.gz> | 4.1 MiB | 未提供 |
| 8.4.10 | end-of-life | <https://download.redis.io/releases/redis-8.4.10.tar.gz> | 4.0 MiB | 未提供 |
| 8.2.13 | maintained | <https://download.redis.io/releases/redis-8.2.13.tar.gz> | 3.8 MiB | 未提供 |
| 8.0.6 | end-of-life | <https://download.redis.io/releases/redis-8.0.6.tar.gz> | 3.7 MiB | 未提供 |
| 7.2.17 | maintained | <https://download.redis.io/releases/redis-7.2.17.tar.gz> | 3.3 MiB | 未提供 |
| 7.0.15 | end-of-life | <https://download.redis.io/releases/redis-7.0.15.tar.gz> | 2.9 MiB | 未提供 |
| 6.2.24 | maintained | <https://download.redis.io/releases/redis-6.2.24.tar.gz> | 2.4 MiB | 未提供 |

### Memcached（1 个版本）

许可证：BSD-3-Clause。工作流运行环境标识：`memcached`。

| 版本 | 类型 | 上游下载地址 | 大小 | 上游 SHA-256 |
| --- | --- | --- | ---: | --- |
| 1.6.47 | stable | <https://www.memcached.org/files/memcached-1.6.47.tar.gz> | 1.2 MiB | 未提供 |

### Pure-FTPd（1 个版本）

许可证：ISC。工作流运行环境标识：`pureftpd`。

| 版本 | 类型 | 上游下载地址 | 大小 | 上游 SHA-256 |
| --- | --- | --- | ---: | --- |
| 1.0.55 | stable | <https://download.pureftpd.org/pub/pure-ftpd/releases/pure-ftpd-1.0.55.tar.gz> | 0.6 MiB | 未提供 |

### phpMyAdmin（4 个版本）

许可证：GPL-2.0。工作流运行环境标识：`phpmyadmin`。

| 版本 | 类型 | 上游下载地址 | 大小 | 上游 SHA-256 |
| --- | --- | --- | ---: | --- |
| 5.2.3 | stable | <https://files.phpmyadmin.net/phpMyAdmin/5.2.3/phpMyAdmin-5.2.3-all-languages.tar.gz> | 13.8 MiB | 未提供 |
| 4.9.11 | legacy | <https://files.phpmyadmin.net/phpMyAdmin/4.9.11/phpMyAdmin-4.9.11-all-languages.tar.gz> | 9.7 MiB | 未提供 |
| 4.4.15.10 | legacy | <https://files.phpmyadmin.net/phpMyAdmin/4.4.15.10/phpMyAdmin-4.4.15.10-all-languages.tar.gz> | 9.3 MiB | 未提供 |
| 4.0.10.20 | legacy | <https://files.phpmyadmin.net/phpMyAdmin/4.0.10.20/phpMyAdmin-4.0.10.20-all-languages.tar.gz> | 6.9 MiB | 未提供 |

### Apache Tomcat（5 个版本）

许可证：Apache-2.0。工作流运行环境标识：`tomcat`。

| 版本 | 类型 | 上游下载地址 | 大小 | 上游 SHA-256 |
| --- | --- | --- | ---: | --- |
| 11.0.30 | supported | <https://downloads.apache.org/tomcat/tomcat-11/v11.0.30/bin/apache-tomcat-11.0.30.tar.gz> | 14.2 MiB | 未提供 |
| 10.1.63 | supported | <https://downloads.apache.org/tomcat/tomcat-10/v10.1.63/bin/apache-tomcat-10.1.63.tar.gz> | 14.1 MiB | 未提供 |
| 9.0.125 | supported | <https://downloads.apache.org/tomcat/tomcat-9/v9.0.125/bin/apache-tomcat-9.0.125.tar.gz> | 12.9 MiB | 未提供 |
| 8.5.100 | end-of-life | <https://archive.apache.org/dist/tomcat/tomcat-8/v8.5.100/bin/apache-tomcat-8.5.100.tar.gz> | 10.4 MiB | 未提供 |
| 7.0.109 | end-of-life | <https://archive.apache.org/dist/tomcat/tomcat-7/v7.0.109/bin/apache-tomcat-7.0.109.tar.gz> | 9.2 MiB | 未提供 |

### OpenLiteSpeed（1 个版本）

许可证：GPL-3.0。工作流运行环境标识：`openlitespeed`。

| 版本 | 类型 | 上游下载地址 | 大小 | 上游 SHA-256 |
| --- | --- | --- | ---: | --- |
| 1.9.6 | latest | <https://github.com/litespeedtech/openlitespeed/archive/refs/tags/v1.9.6.tar.gz> | 未知 | 未提供 |

### Tengine（1 个版本）

许可证：BSD-2-Clause。工作流运行环境标识：`tengine`。

| 版本 | 类型 | 上游下载地址 | 大小 | 上游 SHA-256 |
| --- | --- | --- | ---: | --- |
| 3.2.1 | latest | <https://github.com/alibaba/tengine/archive/refs/tags/3.2.1.tar.gz> | 未知 | 未提供 |

### Docker Engine（1 个版本）

许可证：Apache-2.0。工作流运行环境标识：`docker`。

| 版本 | 类型 | 上游下载地址 | 大小 | 上游 SHA-256 |
| --- | --- | --- | ---: | --- |
| 29.10.2 | latest | <https://download.docker.com/linux/static/stable/x86_64/docker-29.10.2.tgz> | 75.2 MiB | 未提供 |

### PM2（1 个版本）

许可证：AGPL-3.0。工作流运行环境标识：`pm2`。

| 版本 | 类型 | 上游下载地址 | 大小 | 上游 SHA-256 |
| --- | --- | --- | ---: | --- |
| 7.1.4 | latest | <https://registry.npmjs.org/pm2/-/pm2-7.1.4.tgz> | 未知 | 未提供 |

### Node.js（3 个版本）

许可证：MIT。工作流运行环境标识：`nodejs`。

| 版本 | 类型 | 上游下载地址 | 大小 | 上游 SHA-256 |
| --- | --- | --- | ---: | --- |
| 26.15.1 | LTS Lithium | <https://nodejs.org/dist/v26.15.1/node-v26.15.1.tar.gz> | 124.8 MiB | 未提供 |
| 24.24.0 | LTS Krypton | <https://nodejs.org/dist/v24.24.0/node-v24.24.0.tar.gz> | 111.8 MiB | 未提供 |
| 22.24.0 | LTS Jod | <https://nodejs.org/dist/v22.24.0/node-v22.24.0.tar.gz> | 104.2 MiB | 未提供 |

### PostgreSQL（5 个版本）

许可证：PostgreSQL。工作流运行环境标识：`postgresql`。

| 版本 | 类型 | 上游下载地址 | 大小 | 上游 SHA-256 |
| --- | --- | --- | ---: | --- |
| 19.0 | supported | <https://ftp.postgresql.org/pub/source/v19.0/postgresql-19.0.tar.gz> | 30.2 MiB | 未提供 |
| 18.7 | supported | <https://ftp.postgresql.org/pub/source/v18.7/postgresql-18.7.tar.gz> | 29.0 MiB | 未提供 |
| 17.12 | supported | <https://ftp.postgresql.org/pub/source/v17.12/postgresql-17.12.tar.gz> | 27.8 MiB | 未提供 |
| 16.16 | supported | <https://ftp.postgresql.org/pub/source/v16.16/postgresql-16.16.tar.gz> | 32.2 MiB | 未提供 |
| 15.20 | supported | <https://ftp.postgresql.org/pub/source/v15.20/postgresql-15.20.tar.gz> | 30.1 MiB | 未提供 |

## 备用下载地址

- **PHP 5.2.17**：<https://www.php.net/distributions/php-5.2.17.tar.gz>
- **PHP 5.3.29**：<https://museum.php.net/php5/php-5.3.29.tar.gz>
- **PHP 5.4.45**：<https://museum.php.net/php5/php-5.4.45.tar.gz>
- **PHP 5.5.38**：<https://museum.php.net/php5/php-5.5.38.tar.gz>
- **PHP 5.6.40**：<https://museum.php.net/php5/php-5.6.40.tar.gz>
- **PHP 7.0.33**：<https://museum.php.net/php7/php-7.0.33.tar.gz>
- **PHP 7.1.33**：<https://museum.php.net/php7/php-7.1.33.tar.gz>
- **PHP 7.2.34**：<https://museum.php.net/php7/php-7.2.34.tar.gz>
- **PHP 7.3.33**：<https://museum.php.net/php7/php-7.3.33.tar.gz>
- **PHP 7.4.33**：<https://museum.php.net/php7/php-7.4.33.tar.gz>
- **PHP 8.0.30**：<https://museum.php.net/php8/php-8.0.30.tar.gz>
- **PHP 8.1.34**：<https://museum.php.net/php8/php-8.1.34.tar.gz>
- **PHP 8.2.37**：<https://museum.php.net/php8/php-8.2.37.tar.gz>
- **PHP 8.3.38**：<https://museum.php.net/php8/php-8.3.38.tar.gz>
- **PHP 8.4.29**：<https://museum.php.net/php8/php-8.4.29.tar.gz>
- **PHP 8.5.14**：<https://museum.php.net/php8/php-8.5.14.tar.gz>
- **PHP 8.6.1**：<https://museum.php.net/php8/php-8.6.1.tar.gz>
- **MySQL Community Server 5.1.73**：<https://github.com/mysql/mysql-server/archive/refs/tags/mysql-5.1.73.tar.gz>
- **MySQL Community Server 5.5.63**：<https://cdn.mysql.com/Downloads/MySQL-5.5/mysql-5.5.63.tar.gz>
- **MySQL Community Server 5.6.51**：<https://github.com/mysql/mysql-server/archive/refs/tags/mysql-5.6.51.tar.gz>
- **MySQL Community Server 5.7.44**：<https://github.com/mysql/mysql-server/archive/refs/tags/mysql-5.7.44.tar.gz>
- **MySQL Community Server 8.0.46**：<https://github.com/mysql/mysql-server/archive/refs/tags/mysql-8.0.46.tar.gz>
- **MySQL Community Server 8.4.13**：<https://github.com/mysql/mysql-server/archive/refs/tags/mysql-8.4.13.tar.gz>
- **MySQL Community Server 9.0.1**：<https://github.com/mysql/mysql-server/archive/refs/tags/mysql-9.0.1.tar.gz>
- **MySQL Community Server 9.1.2**：<https://cdn.mysql.com/Downloads/MySQL-9.1/mysql-9.1.2.tar.gz>
- **MySQL Community Server 9.2.2**：<https://cdn.mysql.com/Downloads/MySQL-9.2/mysql-9.2.2.tar.gz>
- **MySQL Community Server 9.3.2**：<https://cdn.mysql.com/Downloads/MySQL-9.3/mysql-9.3.2.tar.gz>
- **MySQL Community Server 9.4.2**：<https://cdn.mysql.com/Downloads/MySQL-9.4/mysql-9.4.2.tar.gz>
- **MySQL Community Server 9.5.2**：<https://cdn.mysql.com/Downloads/MySQL-9.5/mysql-9.5.2.tar.gz>
- **MySQL Community Server 9.6.1**：<https://cdn.mysql.com/Downloads/MySQL-9.6/mysql-9.6.1.tar.gz>
- **MySQL Community Server 9.7.4**：<https://github.com/mysql/mysql-server/archive/refs/tags/mysql-9.7.4.tar.gz>
- **MySQL Community Server 26.7.0**：<https://github.com/mysql/mysql-server/archive/refs/tags/mysql-26.7.0.tar.gz>
- **MySQL Community Server 26.10.0**：<https://github.com/mysql/mysql-server/archive/refs/tags/mysql-26.10.0.tar.gz>
- **MariaDB 13.1.2**：<https://archive.mariadb.org/mariadb-13.1.2/source/mariadb-13.1.2.tar.gz>
- **MariaDB 12.3.4**：<https://archive.mariadb.org/mariadb-12.3.4/source/mariadb-12.3.4.tar.gz>
- **MariaDB 11.8.10**：<https://archive.mariadb.org/mariadb-11.8.10/source/mariadb-11.8.10.tar.gz>
- **MariaDB 11.4.14**：<https://archive.mariadb.org/mariadb-11.4.14/source/mariadb-11.4.14.tar.gz>
- **MariaDB 10.11.20**：<https://archive.mariadb.org/mariadb-10.11.20/source/mariadb-10.11.20.tar.gz>
- **MariaDB 10.0.38**：<https://github.com/MariaDB/server/archive/refs/tags/mariadb-10.0.38.tar.gz>
- **MariaDB 10.1.48**：<https://github.com/MariaDB/server/archive/refs/tags/mariadb-10.1.48.tar.gz>
- **MariaDB 10.2.44**：<https://github.com/MariaDB/server/archive/refs/tags/mariadb-10.2.44.tar.gz>
- **MariaDB 10.3.39**：<https://github.com/MariaDB/server/archive/refs/tags/mariadb-10.3.39.tar.gz>
- **MariaDB 10.4.34**：<https://github.com/MariaDB/server/archive/refs/tags/mariadb-10.4.34.tar.gz>
- **MariaDB 10.5.29**：<https://github.com/MariaDB/server/archive/refs/tags/mariadb-10.5.29.tar.gz>
- **MariaDB 10.6.28**：<https://github.com/MariaDB/server/archive/refs/tags/mariadb-10.6.28.tar.gz>
- **Apache HTTP Server 2.4.72**：<https://archive.apache.org/dist/httpd/httpd-2.4.72.tar.gz>
- **Apache Tomcat 11.0.30**：<https://archive.apache.org/dist/tomcat/tomcat-11/v11.0.30/bin/apache-tomcat-11.0.30.tar.gz>
- **Apache Tomcat 10.1.63**：<https://archive.apache.org/dist/tomcat/tomcat-10/v10.1.63/bin/apache-tomcat-10.1.63.tar.gz>
- **Apache Tomcat 9.0.125**：<https://archive.apache.org/dist/tomcat/tomcat-9/v9.0.125/bin/apache-tomcat-9.0.125.tar.gz>
- **Docker Engine 29.10.2**：<https://github.com/moby/moby/archive/refs/tags/docker-v29.10.2.tar.gz>
