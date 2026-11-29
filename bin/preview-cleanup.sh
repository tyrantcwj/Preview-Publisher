#!/usr/bin/env bash
# preview-cleanup.sh — 回收过期预览站点（由 systemd timer 每日触发）
set -euo pipefail

SITES_DIR="${SITES_DIR:-/var/www/sites}"
now=$(date -u +%s)

for meta in "$SITES_DIR"/*/.meta.json; do
  [ -e "$meta" ] || continue
  dir=$(dirname "$meta")
  exp=$(sed -n 's/.*"expires":"\([^"]*\)".*/\1/p' "$meta")
  [ -n "$exp" ] || continue
  exp_s=$(date -u -d "$exp" +%s 2>/dev/null || echo 0)
  if [ "$exp_s" -lt "$now" ]; then
    rm -rf "$dir"
    echo "[$(date -u +%FT%TZ)] removed $dir (expired $exp)"
  fi
done

# 无 meta 的孤儿目录（上传中断残留）保留 3 天
find "$SITES_DIR" -mindepth 1 -maxdepth 1 -type d ! -name '_landing' -mtime +3 -empty -exec rm -rf {} + 2>/dev/null || true

/usr/local/bin/preview-regen-index.sh || true
