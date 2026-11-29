# 阿里云 / DNSPod 泛解析创建说明

## 阿里云（CLI）

```bash
aliyun configure   # 填 AccessKey
# 主机记录 RR 填 "*" 与 "preview"（按你的子域前缀调整）
aliyun dns AddDomainRecord --DomainName imhub.link --RR 'preview'  --Type A --Value VPS_IP --TTL 600
aliyun dns AddDomainRecord --DomainName imhub.link --RR '*.preview' --Type A --Value VPS_IP --TTL 600
```

DNSPod（腾讯云）：

```bash
dnspod-cli record create imhub.link @ A VPS_IP
dnspod-cli record create imhub.link preview A VPS_IP
dnspod-cli record create imhub.link '*.preview' A VPS_IP
```

## 控制台要点

- 记录类型 `A`，主机记录分别填 `preview` 和 `*.preview`（`*` 即泛解析，匹配任意一层标签）。
- TTL 建议 300–600，方便迁移切换。
- 三级更深（`a.b.imhub.link`）泛解析不覆盖，见 README「多层标签方案」。

## 阿里云 DNS-01 证书（不用 Cloudflare 时）

Caddy 插件换成 `github.com/caddy-dns/alidns`，Caddyfile 里：

```
tls {
    dns alidenv {
        access_key_id {env.ALIYUN_AK}
        access_key_secret {env.ALIYUN_SK}
        region_id cn-hangzhou
    }
}
```

Dockerfile 构建改为：`xcaddy build --with github.com/caddy-dns/alidns`
DNSPod 对应插件：`github.com/caddy-dns/dnspod`
