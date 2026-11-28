# tos-app-forgejo

将 [Forgejo](https://codeberg.org/forgejo/forgejo)(AGPL-3.0,Gitea 软分叉的 git 服务)
打包为 [铁威马 TOS](https://www.terra-master.com) 应用中心 **deb 类应用**
(x86_64 + aarch64 双架构)。

**这是什么**:TOS deb 元数据壳 + 可复现构建脚本。上游官方二进制(Codeberg Release
.xz,官方 .sha256 引脚核验)原样打包,打包层不改上游任何内容。

| 项目 | 值 |
|---|---|
| 应用 ID | `forgejo` |
| 应用形态 | deb 类 · open_path(外开浏览器标签)· 端口模式 |
| Web UI | `http://<NAS>:18251`(首次访问进入安装向导:sqlite + 管理员账号) |
| 数据目录 | `/var/lib/forgejo-git`(data/ 仓库与 db、log/、custom/) |
| 配置 | `/etc/forgejo/app.ini`(种子;向导会改写,`INSTALL_LOCK=false`) |
| **vendored git** | Ubuntu jammy **git 2.34.1**(TOS 基座无 git 且 Forgejo 17 要求 ≥2.34.1;GLIBC 符号审查最高 2.34 ≤ TOS 2.35)置于 `/usr/bin/git` + `/usr/lib/git-core` + `/usr/share/git-core/templates`,卸载(purge)随包清理 |
| 版本 | v17.0.2(见 [UPSTREAM](UPSTREAM) 锁定) |
| 许可证 | AGPL-3.0(文本随包:`/usr/local/forgejo/LICENSE`;打包层 MIT;vendored git 为 GPL-2.0,单独标注于 copyright) |

## 为什么内嵌 git

TOS 7 基座没有 git 二进制,而 Forgejo 的仓库操作全部依赖 git(向导亦会硬性校验
版本 ≥2.34.1)。参照 tos-app-listmonk 内嵌便携 PostgreSQL 的先例,本包直接携带
Ubuntu jammy git 2.34.1(amd64 取自 archive.ubuntu.com,arm64 取自
ports.ubuntu.com,deb sha256 双引脚于 UPSTREAM),文件置于 Debian 标准路径,
不修改上游 Forgejo。

## 构建

```bash
./build.sh              # 双架构
./build.sh x86_64       # 单架构
python3 scripts/validate.py   # 元数据回归
```

上游资产缓存于 `.upstream-cache/`(git-ignored),sha256 逐次校验。
依赖库(libcurl/libexpat/libz/libpcre2)在 TOS 基座已具备,经 `ldconfig -p` 实测核验。
