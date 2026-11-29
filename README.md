# 随机网站发布系统（制作即预览）

一条命令把任意站点目录发布成公网可访问的随机预览地址：

```bash
preview ./dist
# => https://swift-otter-4f2a.imhub.link/
```

## 架构

```
本地/CI                                   VPS
┌──────────────┐    rsync/scp/zip     ┌─────────────────────────────┐
│ preview 命令  │ ───────────────────▶ │ /var/www/sites/<随机名>/      │
│ (win/mac/lin) │                     │        ▲                    │
└──────────────┘                     │        │ 按 Host 分发          │
                                      │  Caddy (*.imhub.link)│
浏览器 ──https://<随机名>.imhub.link──▶ │  通配符证书(DNS-01)      │
                                      │  发布 API(可选) + 定时清理    │
                                      └─────────────────────────────┘
DNS: *.imhub.link  A  VPS_IP   （一层泛解析 = 海量三级域名）
```

关键点：**泛解析 DNS 只回答一层标签**，所以随机前缀做在一层上
（`<随机名>.imhub.link`），组合数已接近无限（形容词×名词×16bit），
"二级域名"是 `imhub.link`，"三级域名"是 `xxx.imhub.link`。
若确需 `a.b.preview...` 多层深度，见文末「多层标签方案」。

## Web 管理台

`https://imhub.link/` 就是管理台（本机可直接双击 `server/dashboard.html` 看演示效果）：

- **拖拽 zip 即发布**，带上传进度条，成功即出公网预览链接 + 一键复制
- 站点列表：创建/过期倒计时、大小、搜索过滤，30 秒自动刷新
- 每站点操作：复制链接、**+7 天续期**、删除下线
- 令牌模式：右上角 🔑 填 `PUBLISH_TOKEN`，保存在浏览器本地
- 未部署时打开自动进入**演示模式**（示例数据，所见即最终效果）

## 部署（Debian 12/13 一键）

单文件安装脚本，自带全部服务文件，装完即用。**两种模式**：

### 模式 A：上层反代（`--edge`，域名/证书在更上层网关）

进来的流量只有 `xxx.imhub.link` 这类转发流量时用它：本机只跑纯 HTTP 后端
（`http://VPS_IP:8787`），按 Host 头分发 `*.imhub.link` 的随机站点，TLS 由上层做。

```bash
bash /root/install-debian.sh --edge --domain imhub.link
```

上层网关转发时的 3 个要求（nginx 参考片段安装完会打印）：

```nginx
server {
    server_name ~^(?<sub>[a-z0-9-]+)\.imhub\.link$ *.imhub.link;
    client_max_body_size 210m;            # 放行 200MB zip 上传
    location / {
        proxy_pass http://VPS_IP:8787;
        proxy_set_header Host $host;      # 必须原样透传，后端按它路由
        proxy_set_header X-Forwarded-Proto $scheme;
    }
}
```

- 管理台默认挂 `admin.imhub.link`（`--dashboard-host` 可改）；随机站点 = `<随机名>.imhub.link`。
- 防火墙只对上层网关 IP 放行 8787。
- 上层若是 Cloudflare 免费版，注意上传上限 100MB。

### 模式 B：1Panel（推荐已装 1Panel 的机器）

OpenResty 管 TLS/反代，后端只跑一个容器，面板里 3 步建站：

```bash
bash /root/install-debian.sh --1panel --domain imhub.link --token 你的CF_API_Token
```

面板内操作（创建反向代理网站 → 申请 DNS-01 通配符证书 → 放行端口）见
[1panel-notes.md](1panel-notes.md)，含 nginx 配置要点（`Host` 头与 `client_max_body_size`）。

### 模式 C：独立 Caddy（无面板的干净机器）

```bash
scp install-debian.sh root@VPS_IP:/root/
ssh root@VPS_IP

# 交互式（缺啥问啥）
bash /root/install-debian.sh

# 或全参数免交互（可写进自动化流水线）
bash /root/install-debian.sh \
  --domain imhub.link \
  --token 你的Cloudflare_API_Token \
  --vps-ip 你的VPS_IP
```

脚本一次完成：系统检查 → ufw 放行 → 安装 Docker → **自动创建泛解析 DNS**（给了 CF Token 时）→
写入 `/opt/preview-publish` 全部服务文件 → 构建启动 Caddy+API → **自动签发通配符证书** →
安装每日过期清理定时器 → 打印管理台地址和发布令牌。

> `--token` 留空或加 `--no-dns` 则跳过自动 DNS，需自己在域名后台加两条 A 记录：
> `imhub.link → VPS_IP` 和 `*.imhub.link → VPS_IP`。
> 域名在阿里云/DNSPod 时手动加记录，证书插件替换见 `dns/aliyun-notes.md`。

其他部署方式：

- **Windows 一键推送**：`.\deploy.ps1 -Vps root@VPS_IP -VpsIp VPS_IP -Domain imhub.link -CfToken 令牌`（适合从项目目录整包部署）
- **手动部署**：把项目目录传到 VPS 后 `bash setup-vps.sh`（先填好 `deploy/.env`）

手动逐条执行的等价命令（出问题时逐步排查用）：

```bash
ufw allow 80,443/tcp && ufw allow 443/udp
curl -fsSL https://get.docker.com | sh
install -m755 bin/preview-cleanup.sh bin/preview-regen-index.sh /usr/local/bin/
cp systemd/preview-cleanup.* /etc/systemd/system/ && systemctl daemon-reload
systemctl enable --now preview-cleanup.timer
docker compose --env-file deploy/.env -f deploy/docker-compose.yml up -d --build
```

## 使用（本地开发机）

```bash
# Linux / macOS / WSL / Git Bash
VPS=root@VPS_IP PREVIEW_DOMAIN=imhub.link ./bin/preview.sh ./dist

# Windows PowerShell
.\bin\preview.ps1 -Path .\dist -Vps root@VPS_IP -Domain imhub.link

# 固定名字（做版本对比时很方便）
./bin/preview.sh ./dist myapp-v2        # => https://myapp-v2.imhub.link/

# 保存即发布（开发时 watch）
while inotifywait -re modify,create,close_write ./dist; do ./bin/preview.sh ./dist myapp-dev; done
```

或直接调发布 API（适合接入 Codex/CI/构建流水线）：

```bash
curl -X POST https://imhub.link/api/publish \
  -H "x-publish-token: $TOKEN" -F "file=@dist.zip"
# => {"name":"swift-otter-4f2a","url":"https://swift-otter-4f2a.imhub.link/","expires":"..."}
```

## 组成

| 路径 | 作用 |
| --- | --- |
| `install-debian.sh` | 一键安装脚本（`--1panel` / 独立 Caddy 两模式，自带全部服务文件） |
| `server/dashboard.html` | Web 管理台前端 |
| `server/app.py` | 发布 API + 管理台后端 + 按 Host 分发预览站 |
| `deploy/Caddyfile` | 泛域名路由 + 通配符 TLS（独立 Caddy 模式） |
| `deploy/docker-compose.yml` | Caddy + 发布 API |
| `deploy/docker-compose.1panel.yml` | 1Panel 模式：仅发布 API |
| `1panel-notes.md` | 1Panel 面板内 3 步建站说明 |
| `caddy/Dockerfile` | 带 cloudflare DNS 插件的 Caddy 构建 |
| `bin/preview.sh` / `bin/preview.ps1` | 本地一键发布 CLI |
| `bin/preview-cleanup.sh` | 过期站点回收（systemd timer 驱动） |
| `bin/preview-regen-index.sh` | 生成静态落地页（备用） |
| `dns/` | 泛解析记录创建脚本 |
| `systemd/` | 清理服务与定时器 |

## 安全与运维要点

- 随机名白名单校验 `^[a-z0-9-]{1,63}$`，杜绝路径穿越；zip 解包同样过滤 `..` 与绝对路径。
- 发布 API 设 `PUBLISH_TOKEN`，只监听内网或加 Caddy basic_auth 也可。
- 通配符证书一张覆盖所有三级域名，避免 Let's Encrypt 单域名 50 张/周的签发限速。
- 想延长有效期：发布时 `EXPIRE_DAYS=30`，或在 `.meta.json` 里改 `expires`。
- 删除即下线：`ssh VPS "rm -rf /var/www/sites/<name>"`。

## HTTPS 证书自动化（2026-11-29 实测结论）

- **ACME HTTP-01 协议链路已实测打通**：acme.sh 容器（1Panel 编排 `acme2` 可复用）→ webroot 挑战文件经本系统发布链路对外服务（公网 200 实测）→ Let's Encrypt 账户注册/订单/校验全通过。
- **唯一堵点**：上层网关对 LE 境外验证 IP 的 80 端口连接重置（两次复现 `Connection reset by peer`），HTTP-01 无法完成最后一步。
- 落地路径二选一：
  1. **网关放行** `/.well-known/acme-challenge/`（或 LE 验证 IP 的 80 口）→ 直接复用 `acme2` 编排一键签发；
  2. **DNS-01（推荐，绕开网关）**：`acme.sh --dns dns_ali -d *.imhub.link`，配阿里云 AccessKey 即可签通配符证书并自动续期（imhub.link 托管在阿里云 DNS）。

## 在线更新（v1.2.0+）

管理台右上角「⟳ 更新」按钮一键升级；代码源 GitHub（raw）优先、Gitee 备用：

```bash
curl -H "x-publish-token: <令牌>" https://admin.imhub.link/api/update/check   # 查版本
curl -X POST -H "x-publish-token: <令牌>" https://admin.imhub.link/api/update/run  # 拉取并自动重启
```

## 多层标签方案（可选，a.b.imhub.link）

通配符 DNS/证书都只匹配一层标签。要任意深度：

1. 把 `p.imhub.link` 整个子域 **NS 委派**给 VPS 上的 CoreDNS；
2. CoreDNS template 插件对任意深度查询回答 VPS_IP：
   ```
   p.imhub.link:53 {
       template IN ANY {
           match "^(.+)\.p\.domain\.com\.$"
           answer "{{ .Name }} 300 IN A VPS_IP"
       }
   }
   ```
3. TLS 改用 Caddy `on_demand_tls` + `ask` 校验端点（`server/app.py` 已实现 `/api/tls-check`），
   代价是每个域名单独签发证书，注意 50 张/周限速——深度结构用得少、随机名用一层最稳。
