#!/usr/bin/env bash
# cloudflare-setup.sh — 创建泛解析记录：imhub.link 与 *.imhub.link → VPS_IP
# 需要 CF_API_TOKEN（Zone.DNS Edit 权限）
set -euo pipefail

CF_API_TOKEN="${CF_API_TOKEN:?need CF_API_TOKEN}"
ZONE_NAME="${ZONE_NAME:-imhub.link}"
SUB="${SUB:-preview}"
VPS_IP="${VPS_IP:?need VPS_IP}"

API="https://api.cloudflare.com/client/v4"
AUTH="Authorization: Bearer $CF_API_TOKEN"

zone_id=$(curl -s -H "$AUTH" "$API/zones?name=$ZONE_NAME" \
  | python3 -c 'import sys,json;print(json.load(sys.stdin)["result"][0]["id"])')
echo "zone: $ZONE_NAME ($zone_id)"

for name in "$SUB" "*.$SUB"; do
  echo "--- 创建 A 记录: $name.$ZONE_NAME -> $VPS_IP"
  curl -s -X POST "$API/zones/$zone_id/dns_records" \
    -H "$AUTH" -H "Content-Type: application/json" \
    --data "{\"type\":\"A\",\"name\":\"$name\",\"content\":\"$VPS_IP\",\"ttl\":300,\"proxied\":false}" \
    | python3 -m json.tool
done

echo
echo "完成。验证："
echo "  dig +short $SUB.$ZONE_NAME"
echo "  dig +short test123.$SUB.$ZONE_NAME"
