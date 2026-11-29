#!/usr/bin/env bash
# setup-vps.sh — VPS 一次性部署（Ubuntu/Debian/CentOS 通用）
# 用法：把 preview-publish-system 整个目录传到 VPS（如 /opt/preview-publish-system），
#       然后在该目录里执行:  sudo bash setup-vps.sh
set -euo pipefail
cd "$(dirname "$0")"

[[ $EUID -eq 0 ]] || { echo "请用 root 运行: sudo bash setup-vps.sh"; exit 1; }

SITES_DIR=/var/www/sites

echo "==> [1/6] 防火墙放行 80/443"
if command -v ufw >/dev/null 2>&1; then
  ufw allow 22/tcp >/dev/null 2>&1 || true
  ufw allow 80/tcp >/dev/null 2>&1 || true
  ufw allow 443/tcp >/dev/null 2>&1 || true
  ufw allow 443/udp >/dev/null 2>&1 || true
  echo "    ufw 已放行（云厂商安全组记得同步放行 80/443）"
else
  echo "    未检测到 ufw，跳过（如有 firewalld/安全组请手动放行 80/443）"
fi

echo "==> [2/6] 安装 Docker"
if ! command -v docker >/dev/null 2>&1; then
  curl -fsSL https://get.docker.com | sh
fi
if ! docker compose version >/dev/null 2>&1; then
  (apt-get update -y && apt-get install -y docker-compose-plugin) 2>/dev/null \
    || (yum install -y docker-compose-plugin) 2>/dev/null \
    || echo "    docker compose 插件安装失败，请手动安装 docker-compose-plugin"
fi
systemctl enable --now docker >/dev/null 2>&1 || true

echo "==> [3/6] 创建站点目录"
mkdir -p "$SITES_DIR"

echo "==> [4/6] 安装清理任务（过期站点每日回收）"
install -m755 bin/preview-cleanup.sh bin/preview-regen-index.sh /usr/local/bin/
cp -f systemd/preview-cleanup.service systemd/preview-cleanup.timer /etc/systemd/system/
systemctl daemon-reload
systemctl enable --now preview-cleanup.timer
PREVIEW_DOMAIN="${PREVIEW_DOMAIN:-imhub.link}" SITES_DIR="$SITES_DIR" /usr/local/bin/preview-regen-index.sh

echo "==> [5/6] 检查配置"
if [[ ! -f deploy/.env ]] || grep -q 'replace-me' deploy/.env; then
  echo ""
  echo "    !! 先填写配置再继续："
  echo "       vim deploy/.env        # 填 CF_API_TOKEN（Cloudflare DNS Edit 权限）"
  echo "       # 若域名在阿里云/DNSPod，改用对应 DNS 插件，见 dns/aliyun-notes.md"
  echo ""
  echo "    填好后重新执行: sudo bash setup-vps.sh"
  exit 1
fi

echo "==> [6/6] 启动 Caddy + 发布 API"
docker compose --env-file deploy/.env -f deploy/docker-compose.yml up -d --build

echo ""
echo "==> 部署完成，自检："
sleep 3
docker compose --env-file deploy/.env -f deploy/docker-compose.yml ps
set -a; source deploy/.env; set +a
echo ""
echo "  浏览器打开:  https://$PREVIEW_DOMAIN/"
echo "  证书日志:    docker compose --env-file deploy/.env -f deploy/docker-compose.yml logs caddy | tail -20"
echo "  发布测试:    在任意目录 bash ${PWD}/bin/preview.sh 站点目录   （VPS 变量留空即用本机）"
