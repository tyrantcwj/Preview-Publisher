# 1Panel 部署说明

把 Preview Publisher 接进 1Panel：**OpenResty 负责 TLS 与反代，后端只跑一个容器**。

## 一键安装

```bash
bash install-debian.sh --1panel --domain imhub.link [--token CF_Token] [--vps-ip IP]
```

脚本自动：装 Docker → 建 DNS 泛解析（给 CF Token 时）→ 写入 `/opt/preview-publish` →
启动 `preview-api` 容器（自动接入 `1panel-network`，接入失败则映射 `8787`）→ 装每日清理定时器。

## 1Panel 面板里的 3 步

### 1. 创建反向代理网站

「网站」→「创建网站」→「反向代理」：

| 字段 | 值 |
| --- | --- |
| 主域名 | `imhub.link` |
| 其他域名 | `*.imhub.link`（通配符二级，1Panel 支持） |
| 代理地址 | `http://preview-api:8787`（未接入网络时 `http://服务器IP:8787`） |

创建后进入该网站 →「配置文件」，确认 nginx 段里有（缺则补）：

```nginx
proxy_set_header Host $host;
proxy_set_header X-Real-IP $remote_addr;
proxy_set_header X-Forwarded-Proto $scheme;
client_max_body_size 210m;     # 放行 200MB zip 上传（默认 1MB 会 413）
```

`Host` 头是核心：后端按它区分随机子域名并分发对应站点。

### 2. 申请通配符证书

「网站」→ 该网站 →「证书」→「申请 Let's Encrypt」：

- 域名：`*.imhub.link`（可同时加 `imhub.link`）
- 验证方式：**DNS-01**（通配符必须），选你的 DNS 服务商（Cloudflare / 阿里云 / DNSPod 都支持），按面板提示填 API Key
- 或在「证书」菜单单独申请后绑定到网站；已有证书也可直接上传

### 3. 防火墙

1Panel「安全」页放行 80、443；云厂商安全组同步放行。

## 手工版 compose（不用安装脚本时）

```bash
cd /opt/preview-publish
docker compose --env-file deploy/.env -f deploy/docker-compose.1panel.yml up -d --build
```

网络名以实际为准：`docker network ls | grep 1panel`（常见 `1panel-network`）。
没有 1panel 网络时放开 compose 里的 `ports` 并用 `http://服务器IP:8787` 反代。

## 注意

- **OpenResty 占用 80/443**：1Panel 模式下不要再启动 Caddy 版（`docker-compose.yml`）；
  之前装过 Caddy 版先 `docker compose -f deploy/docker-compose.yml down`。
- 站点静态文件由后端容器托管（按 Host 分发 `/var/www/sites/<随机名>`），OpenResty 纯反代，无需为每个子域建站。
- 每个随机子域名自动使用同一张通配符证书，无需逐个签发。
