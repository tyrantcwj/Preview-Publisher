# 带 cloudflare DNS 插件的 Caddy（DNS-01 签发通配符证书所需）
FROM caddy:2-builder AS builder
RUN xcaddy build --with github.com/caddy-dns/cloudflare

FROM caddy:2
COPY --from=builder /usr/bin/caddy /usr/bin/caddy
