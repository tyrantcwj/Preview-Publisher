#!/usr/bin/env bash
# preview.sh — 一条命令把站点目录发布成随机公网预览地址
# 用法: VPS=root@VPS_IP PREVIEW_DOMAIN=imhub.link ./preview.sh ./dist [固定名]
set -euo pipefail

VPS="${VPS:-root@VPS_IP}"
DOMAIN="${PREVIEW_DOMAIN:-imhub.link}"
SITES_DIR="${SITES_DIR:-/var/www/sites}"
EXPIRE_DAYS="${EXPIRE_DAYS:-7}"
DIR="${1:-.}"
NAME="${2:-}"

ADJ=(swift calm bold keen lucid vivid lucky prime rapid silent amber coral azure noble brisk)
NOUN=(otter fox panda lark wolf ibis lynx owl fern maple ember delta orbit quartz peak)

if [[ -z "$NAME" ]]; then
  NAME="${ADJ[$((RANDOM % ${#ADJ[@]}))]}-${NOUN[$((RANDOM % ${#NOUN[@]}))]}-$(printf '%04x' "$((RANDOM % 65536))")"
fi
[[ "$NAME" =~ ^[a-z0-9-]{1,63}$ ]] || { echo "非法名称: $NAME" >&2; exit 1; }
[[ -d "$DIR" ]] || { echo "目录不存在: $DIR" >&2; exit 1; }

CREATED=$(date -u +%FT%TZ)
EXPIRES=$(date -u -d "+${EXPIRE_DAYS} days" +%FT%TZ 2>/dev/null || date -u -v+"${EXPIRE_DAYS}"d +%FT%TZ)

echo "==> 发布 $DIR -> $NAME.$DOMAIN"
tar -czf - -C "$DIR" . | ssh "$VPS" "set -e
  mkdir -p '$SITES_DIR/$NAME'
  tar -xzf - -C '$SITES_DIR/$NAME'
  printf '{\"name\":\"$NAME\",\"created\":\"$CREATED\",\"expires\":\"$EXPIRES\"}' > '$SITES_DIR/$NAME/.meta.json'
  echo '  部署完成: /var/www/sites/$NAME'"

echo "https://$NAME.$DOMAIN/"
