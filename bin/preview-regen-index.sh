#!/usr/bin/env bash
# preview-regen-index.sh — 生成落地页（已发布站点列表）
set -euo pipefail

SITES_DIR="${SITES_DIR:-/var/www/sites}"
DOMAIN="${PREVIEW_DOMAIN:-imhub.link}"
LANDING="$SITES_DIR/_landing"
mkdir -p "$LANDING"

{
  cat <<'HTML'
<!doctype html>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>Preview Sites</title>
<style>
  body{font:16px/1.7 system-ui,-apple-system,sans-serif;max-width:860px;margin:48px auto;padding:0 20px;color:#1a1a1a}
  h1{font-size:26px} li{margin:8px 0} a{color:#0b57d0;text-decoration:none}
  a:hover{text-decoration:underline} code{background:#f2f3f5;padding:2px 8px;border-radius:6px;font-size:13px;color:#555}
  .muted{color:#888;font-size:13px}
</style>
<h1>Preview Sites</h1>
HTML
  echo "<p class=\"muted\">$(date -u +%FT%TZ) 更新 · <code>${DOMAIN}</code></p><ul>"

  for meta in "$SITES_DIR"/*/.meta.json; do
    [ -e "$meta" ] || continue
    name=$(basename "$(dirname "$meta")")
    created=$(sed -n 's/.*"created":"\([^"]*\)".*/\1/p' "$meta")
    expires=$(sed -n 's/.*"expires":"\([^"]*\)".*/\1/p' "$meta")
    printf '<li><a href="https://%s.%s/">%s.%s</a> <code>创建 %s</code> <code>过期 %s</code></li>\n' \
      "$name" "$DOMAIN" "$name" "$DOMAIN" "${created:-?}" "${expires:-?}"
  done

  echo '</ul>'
} > "$LANDING/index.html"

echo "index regenerated: $LANDING/index.html"
