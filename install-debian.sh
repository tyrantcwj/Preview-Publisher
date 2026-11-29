#!/usr/bin/env bash
# ============================================================
#  Preview Publisher 一键安装脚本
#  兼容: Debian 12 / Debian 13 (Ubuntu 22.04+ 亦可)
#
#  用法:
#    bash install-debian.sh --domain imhub.link --token CF_TOKEN
#    bash install-debian.sh                # 交互式，缺啥问啥
#
#  选项:
#    --domain FQDN         预览入口域名，如 imhub.link（必填）
#    --token TOKEN         Cloudflare API Token，Zone.DNS Edit 权限
#                          （不给则跳过自动建 DNS，需自己加 A 记录）
#    --email EMAIL         证书联系邮箱（默认 admin@根域名）
#    --publish-token TOK   管理台发布令牌（默认自动生成）
#    --expire-days N       预览站保留天数（默认 7）
#    --vps-ip IP           公网 IP（默认自动探测）
#    --edge                上层反代模式：纯 HTTP 后端，TLS/反代由更上层网关处理
#    --1panel              1Panel 模式：只装后端容器，TLS/反代交给 1Panel 的 OpenResty
#    --dashboard-host HOST 管理台域名（默认 admin.<域名>）
#    --no-dns              跳过自动创建 DNS 记录
#    --non-interactive     缺参数直接退出（用于自动化部署）
# ============================================================
set -euo pipefail

DOMAIN="" ; CF_TOKEN="" ; EMAIL="" ; PUBLISH_TOKEN="" ; EXPIRE_DAYS=7
VPS_IP="" ; AUTO_DNS=1 ; NON_INTERACTIVE=0 ; TARGET="caddy" ; DASHBOARD_HOST=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --domain)           DOMAIN="$2"; shift 2 ;;
    --token)            CF_TOKEN="$2"; shift 2 ;;
    --email)            EMAIL="$2"; shift 2 ;;
    --publish-token)    PUBLISH_TOKEN="$2"; shift 2 ;;
    --expire-days)      EXPIRE_DAYS="$2"; shift 2 ;;
    --vps-ip)           VPS_IP="$2"; shift 2 ;;
    --edge)             TARGET="edge"; shift ;;
    --1panel)           TARGET="1panel"; shift ;;
    --dashboard-host)   DASHBOARD_HOST="$2"; shift 2 ;;
    --no-dns)           AUTO_DNS=0; shift ;;
    --non-interactive)  NON_INTERACTIVE=1; shift ;;
    *) echo "未知参数: $1"; exit 1 ;;
  esac
done

echo "=============================================="
echo "  Preview Publisher — 随机预览站发布系统安装"
echo "=============================================="

# ---------- 0. 环境检查 ----------
[[ $EUID -eq 0 ]] || { echo "请用 root 运行: sudo bash install-debian.sh"; exit 1; }

if [[ -f /etc/os-release ]]; then
  . /etc/os-release
  echo "==> 检测系统: ${PRETTY_NAME:-$ID $VERSION_ID}"
  case "${ID:-}" in
    debian|ubuntu) : ;;
    *) echo "    警告: 本脚本按 Debian/Ubuntu 编写，${ID} 上继续尝试" ;;
  esac
else
  echo "    警告: 未检测到 /etc/os-release，继续尝试"
fi

# ---------- 1. 参数收集 ----------
ask() { # ask 变量名 提示语
  local var="$1" prompt="$2"
  [[ -n "${!var}" ]] && return 0
  if [[ $NON_INTERACTIVE -eq 1 ]]; then
    echo "缺少参数: $var（--non-interactive 模式不交互）"; exit 1
  fi
  read -rp "$prompt: " val
  printf -v "$var" '%s' "$val"
}

ask DOMAIN "预览入口域名 (如 imhub.link)"
while [[ "$DOMAIN" != *.* ]]; do
  if [[ $NON_INTERACTIVE -eq 1 ]]; then
    echo "域名格式不对: $DOMAIN（需要形如 imhub.link）"; exit 1
  fi
  read -rp "格式不对，请输入完整域名 (如 imhub.link): " DOMAIN
done

if [[ $AUTO_DNS -eq 1 && -z "$CF_TOKEN" ]]; then
  if [[ $NON_INTERACTIVE -eq 1 || "$TARGET" == "edge" ]]; then
    AUTO_DNS=0
  else
    read -rp "Cloudflare API Token (留空则跳过自动建 DNS，回车继续): " CF_TOKEN
    [[ -n "$CF_TOKEN" ]] || AUTO_DNS=0
  fi
fi

[[ -n "$PUBLISH_TOKEN" ]] || PUBLISH_TOKEN=$(head -c24 /dev/urandom | od -An -tx1 | tr -d ' \n')
[[ -n "$DASHBOARD_HOST" ]] || DASHBOARD_HOST="admin.$DOMAIN"
[[ -n "$VPS_IP" ]] || VPS_IP=$(curl -4 -fsSL --max-time 8 https://api.ipify.org 2>/dev/null || hostname -I 2>/dev/null | awk '{print $1}' || echo "VPS_IP")
if [[ -z "$EMAIL" ]]; then
  ZONE_GUESS=$(echo "$DOMAIN" | awk -F. '{print $(NF-1)"."$NF}')
  EMAIL="admin@$ZONE_GUESS"
fi

echo "==> 配置确认"
echo "    部署模式:   $([[ "$TARGET" == "caddy" ]] && echo "独立 Caddy" || { [[ "$TARGET" == "1panel" ]] && echo "1Panel (OpenResty 反代)" || echo "上层反代 (纯 HTTP 后端)"; })"
echo "    预览域名:   $DOMAIN"
echo "    管理台:     $DASHBOARD_HOST"
echo "    公网 IP:    $VPS_IP"
echo "    证书邮箱:   $EMAIL"
echo "    发布令牌:   $PUBLISH_TOKEN"
echo "    保留天数:   $EXPIRE_DAYS"
echo "    自动 DNS:   $([[ $AUTO_DNS -eq 1 ]] && echo 是 || echo 否)"

# ---------- 2. 防火墙 ----------
echo "==> [1/7] 防火墙放行 22/80/443"
if command -v ufw >/dev/null 2>&1; then
  ufw allow 22/tcp  >/dev/null 2>&1 || true
  ufw allow 80/tcp  >/dev/null 2>&1 || true
  ufw allow 443/tcp >/dev/null 2>&1 || true
  ufw allow 443/udp >/dev/null 2>&1 || true
  echo "    ufw 已放行（云厂商安全组请同步放行 80、443）"
else
  echo "    未检测到 ufw（如有 firewalld/云安全组请放行 80、443）"
fi

# ---------- 3. Docker ----------
echo "==> [2/7] 安装 Docker"
if ! command -v docker >/dev/null 2>&1; then
  curl -fsSL https://get.docker.com | sh >/dev/null
fi
systemctl enable --now docker >/dev/null 2>&1 || true
if docker compose version >/dev/null 2>&1; then
  COMPOSE="docker compose"
elif command -v docker-compose >/dev/null 2>&1; then
  COMPOSE="docker-compose"
else
  (apt-get update -y && apt-get install -y docker-compose-plugin) >/dev/null 2>&1 || true
  COMPOSE="docker compose"
fi
echo "    $($COMPOSE version 2>/dev/null | head -1 || echo docker ok)"

# ---------- 4. 自动创建 DNS ----------
if [[ $AUTO_DNS -eq 1 ]]; then
  echo "==> [3/7] 创建 DNS 泛解析记录"
  ZONE=""
  rest="$DOMAIN"
  while [[ "$rest" == *.* ]]; do
    resp=$(curl -s --max-time 10 -H "Authorization: Bearer $CF_TOKEN" \
      "https://api.cloudflare.com/client/v4/zones?name=$rest")
    if echo "$resp" | grep -q '"id"'; then ZONE="$rest"; break; fi
    rest="${rest#*.}"
  done
  if [[ -z "$ZONE" ]]; then
    echo "    警告: 在 Cloudflare 找不到 $DOMAIN 的 Zone，请手动加 DNS 记录"
  else
    ZONE_ID=$(curl -s -H "Authorization: Bearer $CF_TOKEN" \
      "https://api.cloudflare.com/client/v4/zones?name=$ZONE" \
      | sed -n 's/.*"id":"\([a-f0-9]\{32\}\)".*/\1/p' | head -1)
    for NAME in "$DOMAIN" "*.$DOMAIN"; do
      exists=$(curl -s -H "Authorization: Bearer $CF_TOKEN" \
        "https://api.cloudflare.com/client/v4/zones/$ZONE_ID/dns_records?type=A&name=$NAME")
      if echo "$exists" | grep -q '"count":[1-9]'; then
        echo "    已存在: A $NAME"
      else
        curl -s -X POST "https://api.cloudflare.com/client/v4/zones/$ZONE_ID/dns_records" \
          -H "Authorization: Bearer $CF_TOKEN" -H "Content-Type: application/json" \
          --data "{\"type\":\"A\",\"name\":\"$NAME\",\"content\":\"$VPS_IP\",\"ttl\":300,\"proxied\":false}" \
          >/dev/null && echo "    已创建: A $NAME -> $VPS_IP"
      fi
    done
    echo "    生效验证: dig +short test123.$DOMAIN"
  fi
else
  echo "==> [3/7] 跳过 DNS（记得手动加: A $DOMAIN 和 A *.$DOMAIN -> $VPS_IP）"
fi

# ---------- 5. 写入服务文件 ----------
echo "==> [4/7] 写入 /opt/preview-publish"
INSTALL_DIR=/opt/preview-publish
SITES_DIR=/var/www/sites
mkdir -p "$INSTALL_DIR"/{deploy,caddy,server,bin,systemd} "$SITES_DIR"

# --- 环境配置（此处变量展开） ---
cat > "$INSTALL_DIR/deploy/.env" <<ENVEOF
CF_API_TOKEN=$CF_TOKEN
PREVIEW_DOMAIN=$DOMAIN
DASHBOARD_HOST=$DASHBOARD_HOST
PUBLISH_TOKEN=$PUBLISH_TOKEN
EXPIRE_DAYS=$EXPIRE_DAYS
ENVEOF

# --- Caddyfile（仅独立 Caddy 模式；此处变量展开） ---
if [[ "$TARGET" == "caddy" ]]; then
cat > "$INSTALL_DIR/deploy/Caddyfile" <<CADDYEOF
{
	email $EMAIL
	# 可选：多层标签模式（任意深度子域名）时启用 on-demand TLS
	# on_demand_tls {
	# 	ask http://127.0.0.1:8787/api/tls-check
	# }
}

# 通配符证书签发（DNS-01）
(publish_tls) {
	tls {
		dns cloudflare {env.CF_API_TOKEN}
		resolvers 1.1.1.1
	}
}

# Web 管理台：站点列表 / 拖拽发布 / 删除续期
$DOMAIN {
	import publish_tls
	encode zstd gzip
	reverse_proxy api:8787
	header {
		Strict-Transport-Security "max-age=31536000"
		X-Content-Type-Options "nosniff"
	}
	log {
		output file /var/log/caddy/preview.log
	}
}

# 随机三级域名：<name>.$DOMAIN
*.${DOMAIN} {
	import publish_tls
	root * /var/www/sites/{http.request.host.labels.0}
	encode zstd gzip
	try_files {path} {path}/index.html /index.html
	file_server
	header {
		Strict-Transport-Security "max-age=31536000"
		X-Content-Type-Options "nosniff"
	}
	handle_errors {
		respond "preview site not found or expired" 404
	}
	log {
		output file /var/log/caddy/preview.log
	}
}

# 发布 API
api.$DOMAIN {
	import publish_tls
	reverse_proxy api:8787
}
CADDYEOF
fi

# --- docker-compose ---
if [[ "$TARGET" == "caddy" ]]; then
cat > "$INSTALL_DIR/deploy/docker-compose.yml" <<'COMPEOF'
services:
  caddy:
    build: ../caddy
    restart: unless-stopped
    ports:
      - "80:80"
      - "443:443"
      - "443:443/udp"
    environment:
      CF_API_TOKEN: ${CF_API_TOKEN}
    volumes:
      - ./Caddyfile:/etc/caddy/Caddyfile:ro
      - sites:/var/www/sites
      - caddy_data:/data
      - caddy_config:/config
      - caddy_logs:/var/log/caddy
    depends_on:
      - api

  api:
    build: ../server
    restart: unless-stopped
    ports:
      - "127.0.0.1:8787:8787"
    environment:
      PUBLISH_TOKEN: ${PUBLISH_TOKEN:-}
      PREVIEW_DOMAIN: ${PREVIEW_DOMAIN:-imhub.link}
      DASHBOARD_HOST: ${DASHBOARD_HOST:-}
      EXPIRE_DAYS: ${EXPIRE_DAYS:-7}
    volumes:
      - sites:/var/www/sites

volumes:
  sites:
  caddy_data:
  caddy_config:
  caddy_logs:
COMPEOF
else
  # 1Panel / 上层反代(--edge) 模式：只跑后端容器
  PANEL_NET=""
  if [[ "$TARGET" == "1panel" ]]; then
    PANEL_NET=$(docker network ls --format '{{.Name}}' | grep -E '^1panel' | head -n1 || true)
  fi
  if [[ -n "$PANEL_NET" ]]; then
    cat > "$INSTALL_DIR/deploy/docker-compose.yml" <<'COMPEOF'
services:
  api:
    build: ../server
    container_name: preview-api
    restart: unless-stopped
    environment:
      PUBLISH_TOKEN: ${PUBLISH_TOKEN:-}
      PREVIEW_DOMAIN: ${PREVIEW_DOMAIN:-imhub.link}
      DASHBOARD_HOST: ${DASHBOARD_HOST:-}
      EXPIRE_DAYS: ${EXPIRE_DAYS:-7}
    volumes:
      - sites:/var/www/sites

volumes:
  sites:

networks:
  default:
    external: true
    name: @@NET@@
COMPEOF
    sed -i "s/@@NET@@/$PANEL_NET/" "$INSTALL_DIR/deploy/docker-compose.yml"
    PROXY_UPSTREAM="http://preview-api:8787"
    echo "    已接入 1Panel 网络: $PANEL_NET（反代上游 $PROXY_UPSTREAM）"
  else
    cat > "$INSTALL_DIR/deploy/docker-compose.yml" <<'COMPEOF'
services:
  api:
    build: ../server
    container_name: preview-api
    restart: unless-stopped
    ports:
      - "8787:8787"
    environment:
      PUBLISH_TOKEN: ${PUBLISH_TOKEN:-}
      PREVIEW_DOMAIN: ${PREVIEW_DOMAIN:-imhub.link}
      DASHBOARD_HOST: ${DASHBOARD_HOST:-}
      EXPIRE_DAYS: ${EXPIRE_DAYS:-7}
    volumes:
      - sites:/var/www/sites

volumes:
  sites:
COMPEOF
    PROXY_UPSTREAM="http://$VPS_IP:8787"
    echo "    未接入 1panel 网络，8787 映射到宿主机（反代上游 $PROXY_UPSTREAM）"
  fi
fi

# --- Dockerfiles / requirements ---
cat > "$INSTALL_DIR/caddy/Dockerfile" <<'DOCEOF'
FROM caddy:2-builder AS builder
RUN xcaddy build --with github.com/caddy-dns/cloudflare

FROM caddy:2
COPY --from=builder /usr/bin/caddy /usr/bin/caddy
DOCEOF

cat > "$INSTALL_DIR/server/Dockerfile" <<'DOCEOF'
FROM python:3.12-slim
WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt
COPY app.py dashboard.html ./
EXPOSE 8787
CMD ["uvicorn", "app:app", "--host", "0.0.0.0", "--port", "8787"]
DOCEOF

cat > "$INSTALL_DIR/server/requirements.txt" <<'REQEOF'
fastapi==0.115.*
uvicorn[standard]==0.34.*
python-multipart==0.0.*
REQEOF

# --- 发布 API + 管理台后端 ---
cat > "$INSTALL_DIR/server/app.py" <<'PYEOF'
"""随机预览站发布 API + Web 管理台。

GET  /                     管理台页面（dashboard.html）
GET  /api/health           健康检查
GET  /api/sites            站点列表（含大小/过期时间）
POST /api/publish          multipart file=dist.zip [&name=固定名] -> {name,url,expires}
POST /api/sites/{name}/renew   延长有效期
DELETE /api/sites/{name}   删除站点
GET  /api/tls-check        ?domain=xxx  on_demand_tls 的 ask 校验端点
"""
import json
import mimetypes
import os
import re
import secrets
import shutil
import threading
import time
import urllib.request
import zipfile
from datetime import datetime, timedelta, timezone
from pathlib import Path

from fastapi import FastAPI, File, Header, HTTPException, Query, Request, UploadFile
from fastapi.responses import FileResponse, HTMLResponse, JSONResponse, PlainTextResponse

HERE = Path(__file__).parent
SITES = Path(os.environ.get("SITES_DIR", "/var/www/sites"))
DOMAIN = os.environ.get("PREVIEW_DOMAIN", "imhub.link")
DASHBOARD_HOST = os.environ.get("DASHBOARD_HOST") or f"admin.{DOMAIN}"
TOKEN = os.environ.get("PUBLISH_TOKEN", "")
EXPIRE_DAYS = int(os.environ.get("EXPIRE_DAYS", "7"))
MAX_UPLOAD_MB = 200

__version__ = "1.3.0"
UPDATE_SOURCES = [s.strip() for s in os.environ.get(
    "UPDATE_SOURCES",
    "https://raw.githubusercontent.com/tyrantcwj/Preview-Publisher/main,"
    "https://gitee.com/tyrantcwj/Preview-Publisher/raw/main").split(",") if s.strip()]
UPDATE_FILES = {"VERSION": "VERSION", "server/app.py": "app.py",
                "server/dashboard.html": "dashboard.html",
                "server/requirements.txt": "requirements.txt"}

NAME_RE = re.compile(r"^[a-z0-9-]{1,63}$")

ADJ = ["swift", "calm", "bold", "keen", "lucid", "vivid", "lucky", "prime",
       "rapid", "silent", "amber", "coral", "azure", "noble", "brisk"]
NOUN = ["otter", "fox", "panda", "lark", "wolf", "ibis", "lynx", "owl",
        "fern", "maple", "ember", "delta", "orbit", "quartz", "peak"]

app = FastAPI(title="preview publisher")


def random_name() -> str:
    return f"{secrets.choice(ADJ)}-{secrets.choice(NOUN)}-{secrets.token_hex(2)}"


def auth(x_publish_token: str) -> None:
    if TOKEN and x_publish_token != TOKEN:
        raise HTTPException(status_code=401, detail="bad token")


RESERVED_NAMES = {DASHBOARD_HOST.split(".")[0], "api", "www"}


def valid_name(name: str) -> str:
    if not NAME_RE.match(name) or name.startswith("-") or name in RESERVED_NAMES:
        raise HTTPException(status_code=400, detail="invalid or reserved name")
    return name


def utcnow() -> datetime:
    return datetime.now(timezone.utc)


def iso(dt: datetime) -> str:
    return f"{dt:%Y-%m-%dT%H:%M:%SZ}"


def read_meta(d: Path) -> dict:
    try:
        return json.loads((d / ".meta.json").read_text(encoding="utf-8"))
    except Exception:
        return {}


def write_meta(d: Path, name: str, created: str, expires: str) -> None:
    (d / ".meta.json").write_text(
        json.dumps({"name": name, "created": created, "expires": expires}),
        encoding="utf-8",
    )


def dir_size(d: Path) -> int:
    return sum(f.stat().st_size for f in d.rglob("*") if f.is_file())


def site_info(d: Path) -> dict:
    meta = read_meta(d)
    return {
        "name": d.name,
        "created": meta.get("created"),
        "expires": meta.get("expires"),
        "size": dir_size(d),
    }


def site_dirs() -> list[Path]:
    return sorted(
        (d for d in SITES.iterdir()
         if d.is_dir() and not d.name.startswith(("_", "."))),
        key=lambda p: p.stat().st_mtime,
        reverse=True,
    )


def get_host(request: Request) -> str:
    return (request.headers.get("host") or "").split(":")[0].lower()


def route_host(host: str):
    """(kind, label)：kind ∈ dashboard | site | unknown。站点 = <label>.$DOMAIN 任意层。"""
    if host in (DASHBOARD_HOST, DOMAIN):
        return "dashboard", None
    suffix = "." + DOMAIN
    if host.endswith(suffix):
        label = host[: -len(suffix)].split(".")[0]
        if NAME_RE.match(label) and label not in RESERVED_NAMES:
            return "site", label
    return "unknown", None


def dashboard() -> HTMLResponse:
    return HTMLResponse((HERE / "dashboard.html").read_text(encoding="utf-8"),
                        headers={"Cache-Control": "no-store"})


# ---------- settings ----------

SETTINGS_FILE = HERE / "settings.json"
DOMAIN_RE = re.compile(r"^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$")


def load_settings() -> None:
    global DOMAIN, DASHBOARD_HOST, TOKEN, EXPIRE_DAYS, MAX_UPLOAD_MB, UPDATE_SOURCES, RESERVED_NAMES
    try:
        cfg = json.loads(SETTINGS_FILE.read_text(encoding="utf-8"))
    except Exception:
        return
    DOMAIN = cfg.get("domain") or DOMAIN
    DASHBOARD_HOST = cfg.get("dashboardHost") or DASHBOARD_HOST
    if cfg.get("publishToken") is not None:
        TOKEN = cfg["publishToken"]
    EXPIRE_DAYS = int(cfg.get("expireDays") or EXPIRE_DAYS)
    MAX_UPLOAD_MB = int(cfg.get("maxUploadMb") or MAX_UPLOAD_MB)
    src = cfg.get("updateSources")
    if isinstance(src, list) and src:
        UPDATE_SOURCES = [s for s in src if isinstance(s, str) and s.strip()]
    RESERVED_NAMES = {DASHBOARD_HOST.split(".")[0], "api", "www"}


def persist_settings() -> None:
    SETTINGS_FILE.write_text(json.dumps({
        "domain": DOMAIN, "dashboardHost": DASHBOARD_HOST, "publishToken": TOKEN,
        "expireDays": EXPIRE_DAYS, "maxUploadMb": MAX_UPLOAD_MB,
        "updateSources": UPDATE_SOURCES,
    }, ensure_ascii=False, indent=2), encoding="utf-8")


def mask_token(t: str) -> str:
    return (t[:4] + "…" + t[-4:]) if len(t) > 12 else ("•" * len(t) if t else "")


load_settings()


def local_version() -> str:
    try:
        return (HERE / "VERSION").read_text(encoding="utf-8").strip()
    except Exception:
        return __version__


def _fetch(url: str) -> bytes:
    req = urllib.request.Request(url, headers={"User-Agent": "Preview-Publisher-Updater"})
    with urllib.request.urlopen(req, timeout=20) as r:
        return r.read()


def fetch_remote_version():
    for base in UPDATE_SOURCES:
        try:
            return _fetch(f"{base}/VERSION").decode("utf-8").strip(), base
        except Exception:
            continue
    return None, None


@app.get("/", response_class=HTMLResponse)
async def index(request: Request):
    kind, label = route_host(get_host(request))
    if kind == "site":
        idx = SITES / label / "index.html"
        if idx.is_file():
            return FileResponse(idx)
        return HTMLResponse("preview site not found or expired", status_code=404)
    if kind == "unknown":
        raise HTTPException(status_code=404, detail="unknown host")
    return dashboard()


@app.get("/api/health")
async def health():
    return {"ok": True, "domain": DOMAIN, "token_required": bool(TOKEN),
            "version": local_version()}


@app.get("/api/sites")
async def sites(x_publish_token: str = Header("")):
    auth(x_publish_token)
    return {
        "domain": DOMAIN,
        "expire_days": EXPIRE_DAYS,
        "sites": [site_info(d) for d in site_dirs()[:200]],
    }


@app.post("/api/publish")
async def publish(
    file: UploadFile = File(...),
    name: str | None = None,
    x_publish_token: str = Header(""),
):
    auth(x_publish_token)

    name = random_name() if name is None else valid_name(name.lower())
    dest = SITES / name
    if dest.exists():
        shutil.rmtree(dest)
    dest.mkdir(parents=True)

    tmp_zip = SITES / f".upload-{secrets.token_hex(4)}.zip"
    size = 0
    with tmp_zip.open("wb") as f:
        while chunk := await file.read(1 << 20):
            size += len(chunk)
            if size > MAX_UPLOAD_MB << 20:
                f.close()
                tmp_zip.unlink(missing_ok=True)
                shutil.rmtree(dest, ignore_errors=True)
                raise HTTPException(status_code=413, detail="zip too large")
            f.write(chunk)

    with zipfile.ZipFile(tmp_zip) as zf:
        for entry in zf.infolist():
            p = Path(entry.filename)
            if p.is_absolute() or ".." in p.parts:
                tmp_zip.unlink(missing_ok=True)
                shutil.rmtree(dest, ignore_errors=True)
                raise HTTPException(status_code=400, detail="unsafe path in zip")
        zf.extractall(dest)
    tmp_zip.unlink(missing_ok=True)

    created = utcnow()
    expires = created + timedelta(days=EXPIRE_DAYS)
    write_meta(dest, name, iso(created), iso(expires))

    return JSONResponse({
        "name": name,
        "url": f"https://{name}.{DOMAIN}/",
        "created": iso(created),
        "expires": iso(expires),
    })


@app.post("/api/sites/{name}/renew")
async def renew(name: str, x_publish_token: str = Header("")):
    auth(x_publish_token)
    valid_name(name)
    dest = SITES / name
    if not dest.is_dir():
        raise HTTPException(status_code=404, detail="site not found")
    meta = read_meta(dest)
    created = meta.get("created", iso(utcnow()))
    expires = utcnow() + timedelta(days=EXPIRE_DAYS)
    write_meta(dest, name, created, iso(expires))
    return {"name": name, "expires": iso(expires)}


@app.delete("/api/sites/{name}")
async def delete_site(name: str, x_publish_token: str = Header("")):
    auth(x_publish_token)
    valid_name(name)
    dest = SITES / name
    if not dest.is_dir():
        raise HTTPException(status_code=404, detail="site not found")
    shutil.rmtree(dest)
    return {"deleted": name}


@app.get("/api/update/check")
async def update_check(x_publish_token: str = Header("")):
    auth(x_publish_token)
    latest, source = fetch_remote_version()
    return {"current": local_version(), "latest": latest, "source": source,
            "upToDate": latest is not None and latest == local_version(),
            "sources": UPDATE_SOURCES}


@app.post("/api/update/run")
async def update_run(x_publish_token: str = Header("")):
    auth(x_publish_token)
    downloaded, source = {}, None
    for base in UPDATE_SOURCES:
        ok = {}
        try:
            for remote, local in UPDATE_FILES.items():
                ok[local] = _fetch(f"{base}/{remote}")
            downloaded, source = ok, base
            break
        except Exception:
            continue
    if not downloaded:
        raise HTTPException(status_code=502, detail="all update sources failed")
    if (HERE / "app.py").is_file() and not (HERE / "app.py.bak").exists():
        shutil.copy2(HERE / "app.py", HERE / "app.py.bak")
    for local, data in downloaded.items():
        (HERE / local).write_bytes(data)

    def _restart():
        time.sleep(1.5)
        os._exit(7)

    threading.Thread(target=_restart, daemon=True).start()
    return {"updated": True, "from": source,
            "version": downloaded.get("VERSION", b"").decode("utf-8", "replace").strip(),
            "files": sorted(downloaded), "note": "服务即将自动重启"}


@app.get("/api/settings")
async def get_settings(x_publish_token: str = Header("")):
    auth(x_publish_token)
    return {"domain": DOMAIN, "dashboardHost": DASHBOARD_HOST,
            "expireDays": EXPIRE_DAYS, "maxUploadMb": MAX_UPLOAD_MB,
            "updateSources": UPDATE_SOURCES, "publishTokenMasked": mask_token(TOKEN),
            "version": local_version(), "sitesDir": str(SITES)}


@app.post("/api/settings")
async def save_settings(payload: dict, x_publish_token: str = Header("")):
    global DOMAIN, DASHBOARD_HOST, EXPIRE_DAYS, MAX_UPLOAD_MB, UPDATE_SOURCES, RESERVED_NAMES
    auth(x_publish_token)
    domain = str(payload.get("domain") or DOMAIN).lower().strip()
    dash = str(payload.get("dashboardHost") or DASHBOARD_HOST).lower().strip()
    if not DOMAIN_RE.match(domain):
        raise HTTPException(status_code=400, detail="域名格式不正确")
    if not (dash == domain or (dash.endswith("." + domain) and DOMAIN_RE.match(dash))):
        raise HTTPException(status_code=400, detail="管理台域名需为该域名本身或其子域")
    try:
        expire = int(payload.get("expireDays"))
        mx = int(payload.get("maxUploadMb"))
    except Exception:
        raise HTTPException(status_code=400, detail="保留天数/上传上限需为整数")
    if not (1 <= expire <= 365) or not (1 <= mx <= 2048):
        raise HTTPException(status_code=400, detail="数值超出范围（保留 1-365 天，上限 1-2048 MB）")
    src = payload.get("updateSources")
    if isinstance(src, str):
        src = [s.strip() for s in src.splitlines() if s.strip()]
    if not isinstance(src, list) or not all(
            isinstance(s, str) and s.startswith("http") for s in src):
        raise HTTPException(status_code=400, detail="更新源需为 http(s) 地址列表")
    DOMAIN, DASHBOARD_HOST, EXPIRE_DAYS, MAX_UPLOAD_MB = domain, dash, expire, mx
    if src:
        UPDATE_SOURCES = src
    RESERVED_NAMES = {DASHBOARD_HOST.split(".")[0], "api", "www"}
    persist_settings()
    return await get_settings(x_publish_token)


@app.post("/api/settings/token")
async def rotate_token(x_publish_token: str = Header("")):
    global TOKEN
    auth(x_publish_token)
    TOKEN = secrets.token_hex(16)
    persist_settings()
    return {"publishToken": TOKEN}


@app.get("/api/tls-check")
async def tls_check(domain: str = Query(...)):
    label = domain.lower().removesuffix("." + DOMAIN)
    first = label.split(".")[0]
    if NAME_RE.match(first) and (SITES / first).is_dir():
        return PlainTextResponse("ok")
    raise HTTPException(status_code=404, detail="unknown site")


@app.get("/{full_path:path}")
async def static_or_404(full_path: str, request: Request):
    """按 Host 分发预览站静态文件（上层反代/1Panel 模式下由本服务直接托管）。"""
    kind, label = route_host(get_host(request))
    if kind != "site":
        raise HTTPException(status_code=404, detail="not found")
    root = (SITES / label).resolve()
    if not root.is_dir():
        return HTMLResponse("preview site not found or expired", status_code=404)
    rel = full_path.strip("/")
    target = (root / rel).resolve() if rel else root / "index.html"
    if target != root and root not in target.parents:
        raise HTTPException(status_code=404, detail="not found")
    if target.is_dir():
        target = target / "index.html"
    if target.is_file():
        return FileResponse(target, media_type=mimetypes.guess_type(str(target))[0])
    fallback = root / "index.html"
    if fallback.is_file() and "." not in Path(rel).name:
        return FileResponse(fallback)
    raise HTTPException(status_code=404, detail="not found")
PYEOF

# --- 管理台前端 ---
cat > "$INSTALL_DIR/server/dashboard.html" <<'HTMLEOF'
<!doctype html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>Preview Publisher</title>
<style>
:root{
  --bg:#0e1014; --panel:#161a22; --panel2:#1c2230; --line:#252c3a;
  --text:#e8ebf2; --muted:#8b93a5; --accent:#4f8cff; --accent2:#7c5cff;
  --ok:#2fd48f; --warn:#ffb84d; --danger:#ff5f6d;
}
*{box-sizing:border-box}
body{margin:0;background:var(--bg);color:var(--text);font:15px/1.6 -apple-system,"Segoe UI","Microsoft YaHei",sans-serif}
.wrap{max-width:1080px;margin:0 auto;padding:28px 20px 60px}
header{display:flex;align-items:center;justify-content:space-between;gap:16px;flex-wrap:wrap}
.brand{display:flex;align-items:center;gap:10px;font-size:20px;font-weight:700}
.logo{width:34px;height:34px;border-radius:10px;display:grid;place-items:center;background:linear-gradient(135deg,var(--accent),var(--accent2));font-size:17px}
.badge{font-size:12px;font-weight:600;color:#cdd6ea;background:var(--panel2);border:1px solid var(--line);padding:3px 10px;border-radius:99px}
.tools{display:flex;gap:10px;align-items:center}
input,button{font:inherit;color:var(--text);background:var(--panel);border:1px solid var(--line);border-radius:10px;padding:9px 13px;outline:none}
input:focus{border-color:var(--accent)}
button{cursor:pointer;transition:.15s}
button:hover{border-color:var(--accent);transform:translateY(-1px)}
.btn-primary{background:linear-gradient(135deg,var(--accent),var(--accent2));border:none;font-weight:600}
.stats{display:grid;grid-template-columns:repeat(auto-fit,minmax(160px,1fr));gap:14px;margin:24px 0}
.stat{background:var(--panel);border:1px solid var(--line);border-radius:14px;padding:16px 18px}
.stat b{font-size:24px;display:block}
.stat span{color:var(--muted);font-size:13px}
.drop{background:var(--panel);border:1.5px dashed var(--line);border-radius:16px;padding:30px;text-align:center;margin:8px 0 26px;transition:.2s}
.drop.over{border-color:var(--accent);background:#182032}
.drop-icon{font-size:34px}
.link{color:var(--accent);cursor:pointer}
.muted{color:var(--muted);font-size:13px}
.name-in{width:170px;padding:6px 10px;font-size:13px}
.progress{height:8px;border-radius:99px;background:var(--panel2);overflow:hidden;margin:14px auto 0;max-width:420px}
.bar{height:100%;width:0;background:linear-gradient(90deg,var(--accent),var(--accent2));transition:.2s}
.result{margin:16px auto 0;max-width:620px;background:#12251c;border:1px solid #1e4633;border-radius:12px;padding:12px 16px;display:flex;align-items:center;gap:12px;flex-wrap:wrap;justify-content:center}
.result a{color:var(--ok);font-weight:600;word-break:break-all}
table{width:100%;border-collapse:collapse;background:var(--panel);border:1px solid var(--line);border-radius:14px;overflow:hidden}
th,td{padding:12px 14px;text-align:left;border-bottom:1px solid var(--line);white-space:nowrap}
th{color:var(--muted);font-size:12px;font-weight:600;text-transform:uppercase;letter-spacing:.4px;background:var(--panel2)}
tr:last-child td{border-bottom:none}
tbody tr:hover{background:#1a2130}
.site a{color:var(--text);text-decoration:none;font-weight:600}
.site a:hover{color:var(--accent)}
.tag{font-size:12px;padding:2px 9px;border-radius:99px;font-weight:600}
.tag.ok{color:var(--ok);background:#12251c}
.tag.warn{color:var(--warn);background:#2b2110}
.tag.danger{color:var(--danger);background:#2b1315}
.act{display:flex;gap:6px}
.act button{padding:5px 10px;font-size:12.5px;border-radius:8px}
.empty{padding:50px 0;text-align:center;color:var(--muted)}
.modal-bg{position:fixed;inset:0;background:rgba(0,0,0,.55);display:none;place-items:center;z-index:10}
.modal-bg.show{display:grid}
.modal{background:var(--panel);border:1px solid var(--line);border-radius:16px;padding:22px;width:min(420px,92vw)}
.modal h3{margin:0 0 12px}
.modal .row{display:flex;gap:10px;margin-top:14px;justify-content:flex-end}
.demo-banner{background:#2b2110;border:1px solid #4a3a17;color:var(--warn);border-radius:12px;padding:10px 16px;margin:18px 0;font-size:13.5px}
@media(max-width:720px){.hide-sm{display:none}}
.form-grid{display:grid;grid-template-columns:110px 1fr;gap:10px 12px;align-items:center;margin:14px 0}
.form-grid label{color:var(--muted);font-size:13px}
.form-grid input,.form-grid textarea{width:100%}
</style>
</head>
<body>
<div class="wrap">
  <header>
    <div class="brand">
      <div class="logo">⚡</div> Preview Publisher
      <span class="badge" id="domainBadge">imhub.link</span>
    </div>
    <div class="tools">
      <input id="search" placeholder="搜索站点…" style="width:180px">
      <button id="refreshBtn">⟳ 刷新</button>
      <button id="updateBtn">⟳ 更新</button>
      <button id="settingsBtn">⚙ 设置</button>
      <button id="tokenBtn">🔑 令牌</button>
    </div>
  </header>

  <div class="demo-banner" id="demoBanner" hidden>
    演示模式：当前展示示例数据。部署到 VPS 后，本页面即为真实管理台。
  </div>

  <div class="stats">
    <div class="stat"><b id="statTotal">0</b><span>在线站点</span></div>
    <div class="stat"><b id="statSoon">0</b><span>24 小时内过期</span></div>
    <div class="stat"><b id="statSize">0 B</b><span>占用空间</span></div>
    <div class="stat"><b id="statKeep">7 天</b><span>默认保留期</span></div>
  </div>

  <div class="drop" id="drop">
    <div class="drop-icon">📦</div>
    <p style="margin:8px 0 4px"><b>拖拽 zip 到这里，即时发布</b></p>
    <p class="muted">或 <label class="link" for="file">选择 zip 文件</label>
      &nbsp;·&nbsp; 固定名（可选）<input id="nameInput" class="name-in" placeholder="my-app-v2">
    </p>
    <input type="file" id="file" accept=".zip" hidden>
    <div class="progress" id="progress" hidden><div class="bar" id="bar"></div></div>
    <div class="result" id="result" hidden></div>
  </div>

  <table>
    <thead>
      <tr>
        <th>站点</th><th class="hide-sm">创建时间</th><th>过期</th><th class="hide-sm">大小</th><th>操作</th>
      </tr>
    </thead>
    <tbody id="rows"></tbody>
  </table>
  <div class="empty" id="empty" hidden>还没有站点 — 拖个 zip 上来试试</div>
</div>

<div class="modal-bg" id="settingsModal">
  <div class="modal" style="width:min(560px,94vw)">
    <h3>⚙ 系统设置</h3>
    <div class="form-grid">
      <label>预览域名</label><input id="setDomain" placeholder="imhub.link">
      <label>管理台域名</label><input id="setDash" placeholder="admin.imhub.link">
      <label>默认保留(天)</label><input id="setExpire" type="number" min="1" max="365">
      <label>上传上限(MB)</label><input id="setMax" type="number" min="1" max="2048">
      <label>更新源</label><textarea id="setSources" rows="3" placeholder="每行一个 https:// 地址，GitHub 优先、Gitee 备用"></textarea>
      <label>发布令牌</label>
      <div style="display:flex;gap:8px">
        <input id="setToken" readonly style="flex:1">
        <button id="rotateToken">生成新令牌</button>
      </div>
    </div>
    <p class="muted">版本 <b id="setVersion"></b> · 站点目录 <span id="setDir"></span></p>
    <div class="row">
      <button id="settingsCancel">取消</button>
      <button class="btn-primary" id="settingsSave">保存</button>
    </div>
  </div>
</div>

<div class="modal-bg" id="tokenModal">
  <div class="modal">
    <h3>发布令牌</h3>
    <p class="muted">服务器设置 PUBLISH_TOKEN 时需要填写；只保存在本浏览器。</p>
    <input id="tokenInput" placeholder="x-publish-token" style="width:100%">
    <div class="row">
      <button id="tokenCancel">取消</button>
      <button class="btn-primary" id="tokenSave">保存</button>
    </div>
  </div>
</div>

<script>
const $ = id => document.getElementById(id);
const state = { token: localStorage.getItem('pp_token') || '', sites: [], demo: false };

const toDate = iso => new Date(iso.endsWith('Z') ? iso : iso + 'Z');

function fmtSize(b) {
  if (b == null) return '—';
  const u = ['B', 'KB', 'MB', 'GB'];
  let i = 0;
  while (b >= 1024 && i < 3) { b /= 1024; i++; }
  return b.toFixed(i ? 1 : 0) + ' ' + u[i];
}

function fmtRel(iso) {
  if (!iso) return '—';
  const diff = toDate(iso) - new Date();
  const abs = Math.abs(diff), h = abs / 36e5;
  let s;
  if (h < 1) s = Math.max(1, Math.round(abs / 6e4)) + ' 分钟';
  else if (h < 24) s = Math.round(h) + ' 小时';
  else s = Math.round(h / 24) + ' 天';
  return diff > 0 ? s + '后' : s + '前';
}

function fmtDate(iso) {
  if (!iso) return '—';
  return toDate(iso).toLocaleString('zh-CN', { hour12: false });
}

function tagFor(iso) {
  if (!iso) return '<span class="tag ok">永久</span>';
  const h = (toDate(iso) - new Date()) / 36e5;
  if (h < 0) return '<span class="tag danger">已过期</span>';
  if (h < 24) return '<span class="tag warn">' + fmtRel(iso) + '</span>';
  return '<span class="tag ok">' + fmtRel(iso) + '</span>';
}

const headers = () => state.token ? { 'x-publish-token': state.token } : {};
const domainOf = () => $('domainBadge').dataset.domain || 'imhub.link';
const siteUrl = name => 'https://' + name + '.' + domainOf() + '/';

async function load() {
  try {
    const r = await fetch('/api/sites', { headers: headers() });
    if (!r.ok) throw new Error(r.status);
    const data = await r.json();
    state.demo = false;
    state.sites = data.sites || [];
    $('domainBadge').textContent = data.domain || 'imhub.link';
    $('domainBadge').dataset.domain = data.domain || 'imhub.link';
    $('statKeep').textContent = (data.expire_days || 7) + ' 天';
    $('demoBanner').hidden = true;
  } catch (e) {
    state.demo = true;
    $('demoBanner').hidden = false;
    const now = Date.now();
    const iso = t => new Date(t).toISOString().slice(0, 19) + 'Z';
    state.sites = [
      { name: 'swift-otter-4f2a', created: iso(now - 2 * 864e5), expires: iso(now + 5 * 864e5), size: 4821340 },
      { name: 'brisk-lynx-9c31', created: iso(now - 6 * 36e5), expires: iso(now + 20 * 36e5), size: 1284300 },
      { name: 'my-app-v2', created: iso(now - 5 * 864e5), expires: iso(now + 2 * 864e5), size: 26314222 },
      { name: 'vivid-quartz-7e08', created: iso(now - 20 * 864e5), expires: iso(now - 3 * 864e5), size: 902331 },
    ];
    $('statKeep').textContent = '7 天';
  }
  render();
}

function render() {
  const q = $('search').value.trim().toLowerCase();
  const sites = state.sites.filter(s => !q || s.name.includes(q));
  $('statTotal').textContent = state.sites.length;
  $('statSoon').textContent = state.sites.filter(s => {
    if (!s.expires) return false;
    const h = (toDate(s.expires) - new Date()) / 36e5;
    return h > 0 && h < 24;
  }).length;
  $('statSize').textContent = fmtSize(state.sites.reduce((a, s) => a + (s.size || 0), 0));

  $('rows').innerHTML = sites.map(s => `
    <tr>
      <td class="site"><a href="${siteUrl(s.name)}" target="_blank">${s.name}</a>
        <div class="muted">${s.name}.${domainOf()}</div></td>
      <td class="hide-sm muted">${fmtDate(s.created)}</td>
      <td>${tagFor(s.expires)}</td>
      <td class="hide-sm muted">${fmtSize(s.size)}</td>
      <td><div class="act">
        <button onclick="copyUrl('${s.name}')">复制</button>
        <button onclick="renew('${s.name}')">+7 天</button>
        <button onclick="delSite('${s.name}')" style="color:var(--danger)">删除</button>
      </div></td>
    </tr>`).join('');
  $('empty').hidden = sites.length > 0;
}

function toast(msg) {
  const t = document.createElement('div');
  t.textContent = msg;
  t.style.cssText = 'position:fixed;bottom:24px;left:50%;transform:translateX(-50%);background:#1c2230;border:1px solid #252c3a;padding:10px 18px;border-radius:10px;z-index:20';
  document.body.appendChild(t);
  setTimeout(() => t.remove(), 2200);
}

async function copyUrl(name) {
  await navigator.clipboard.writeText(siteUrl(name));
  toast('已复制 ' + siteUrl(name));
}

async function delSite(name) {
  if (!confirm('删除 ' + name + ' ？删除后立即下线')) return;
  if (state.demo) {
    state.sites = state.sites.filter(s => s.name !== name);
    render();
    return;
  }
  await fetch('/api/sites/' + name, { method: 'DELETE', headers: headers() });
  load();
}

async function renew(name) {
  if (state.demo) { toast('演示模式：已模拟延长'); return; }
  await fetch('/api/sites/' + name + '/renew', { method: 'POST', headers: headers() });
  load();
  toast(name + ' 有效期已延长');
}

function upload(file) {
  const name = $('nameInput').value.trim();
  const fd = new FormData();
  fd.append('file', file);
  $('result').hidden = true;
  $('progress').hidden = false;
  $('bar').style.width = '0%';

  const xhr = new XMLHttpRequest();
  xhr.open('POST', '/api/publish' + (name ? '?name=' + encodeURIComponent(name) : ''));
  for (const [k, v] of Object.entries(headers())) xhr.setRequestHeader(k, v);
  xhr.upload.onprogress = e => {
    if (e.lengthComputable) $('bar').style.width = (e.loaded / e.total * 100) + '%';
  };
  xhr.onload = () => {
    $('progress').hidden = true;
    $('result').hidden = false;
    if (xhr.status >= 300) {
      $('result').innerHTML = '<span style="color:var(--danger)">发布失败：' + xhr.responseText + '</span>';
      return;
    }
    const d = JSON.parse(xhr.responseText);
    $('result').innerHTML = '🎉 发布成功 → <a href="' + d.url + '" target="_blank">' + d.url + '</a>' +
      ' <button data-url="' + d.url + '" class="copy-btn">复制</button>';
    $('result').querySelector('.copy-btn').onclick = ev => {
      navigator.clipboard.writeText(ev.target.dataset.url);
      toast('已复制');
    };
    load();
  };
  xhr.onerror = () => {
    $('progress').hidden = true;
    $('result').hidden = false;
    $('result').innerHTML = '<span style="color:var(--danger)">网络错误，发布失败</span>';
  };
  xhr.send(fd);
}

$('file').addEventListener('change', e => e.target.files[0] && upload(e.target.files[0]));
$('refreshBtn').addEventListener('click', load);
$('search').addEventListener('input', render);

const drop = $('drop');
['dragover', 'dragenter'].forEach(ev => drop.addEventListener(ev, e => {
  e.preventDefault();
  drop.classList.add('over');
}));
['dragleave', 'drop'].forEach(ev => drop.addEventListener(ev, e => {
  e.preventDefault();
  drop.classList.remove('over');
}));
drop.addEventListener('drop', e => {
  const f = e.dataTransfer.files[0];
  if (f) upload(f);
});

$('tokenBtn').addEventListener('click', () => {
  $('tokenInput').value = state.token;
  $('tokenModal').classList.add('show');
});
$('updateBtn').addEventListener('click', () => checkUpdate(false));
$('tokenCancel').addEventListener('click', () => $('tokenModal').classList.remove('show'));
$('tokenSave').addEventListener('click', () => {
  state.token = $('tokenInput').value.trim();
  localStorage.setItem('pp_token', state.token);
  $('tokenModal').classList.remove('show');
  load();
});

async function checkUpdate(silent) {
  try {
    const r = await fetch('/api/update/check', { headers: headers() });
    const d = await r.json();
    if (d.current) $('updateBtn').textContent = 'v' + d.current;
    if (!d.latest) { if (!silent) toast('更新源不可达，请稍后重试'); return; }
    if (d.upToDate) { if (!silent) toast('已是最新版本 v' + d.current); return; }
    if (!confirm('发现新版本 v' + d.latest + '（当前 v' + d.current + '），立即更新并重启服务？')) return;
    const r2 = await fetch('/api/update/run', { method: 'POST', headers: headers() });
    if (!r2.ok) { toast('更新失败：' + (await r2.text())); return; }
    toast('更新成功，服务重启中…约 10 秒后自动刷新');
    setTimeout(() => location.reload(), 10000);
  } catch (e) {
    if (!silent) toast('更新检查失败');
  }
}

async function openSettings() {
  try {
    const r = await fetch('/api/settings', { headers: headers() });
    if (!r.ok) throw new Error();
    const d = await r.json();
    $('setDomain').value = d.domain || '';
    $('setDash').value = d.dashboardHost || '';
    $('setExpire').value = d.expireDays;
    $('setMax').value = d.maxUploadMb;
    $('setSources').value = (d.updateSources || []).join('\n');
    $('setToken').value = d.publishTokenMasked || '••••';
    $('setVersion').textContent = 'v' + (d.version || '?');
    $('setDir').textContent = d.sitesDir || '';
    $('settingsModal').classList.add('show');
  } catch (e) {
    toast('读取设置失败');
  }
}

async function saveSettings() {
  const body = {
    domain: $('setDomain').value.trim(),
    dashboardHost: $('setDash').value.trim(),
    expireDays: Number($('setExpire').value),
    maxUploadMb: Number($('setMax').value),
    updateSources: $('setSources').value,
  };
  try {
    const r = await fetch('/api/settings', {
      method: 'POST',
      headers: { ...headers(), 'Content-Type': 'application/json' },
      body: JSON.stringify(body),
    });
    if (!r.ok) { toast('保存失败：' + (await r.text()).slice(0, 120)); return; }
    $('settingsModal').classList.remove('show');
    toast('设置已保存并即时生效');
    load();
  } catch (e) {
    toast('保存失败');
  }
}

async function rotateToken() {
  if (!confirm('生成新令牌后旧令牌立即失效（CLI/API 需同步更换）。继续？')) return;
  try {
    const r = await fetch('/api/settings/token', { method: 'POST', headers: headers() });
    if (!r.ok) throw new Error();
    const d = await r.json();
    $('setToken').value = d.publishToken.slice(0, 4) + '…' + d.publishToken.slice(-4);
    state.token = d.publishToken;
    localStorage.setItem('pp_token', d.publishToken);
    toast('新令牌已生成并生效');
  } catch (e) {
    toast('生成失败');
  }
}

$('settingsBtn').addEventListener('click', openSettings);
$('settingsCancel').addEventListener('click', () => $('settingsModal').classList.remove('show'));
$('settingsSave').addEventListener('click', saveSettings);
$('rotateToken').addEventListener('click', rotateToken);

load();
checkUpdate(true);
setInterval(load, 30000);
</script>
</body>
</html>
HTMLEOF

# --- 过期清理 ---
cat > "$INSTALL_DIR/bin/preview-cleanup.sh" <<'CLENDEOF'
#!/usr/bin/env bash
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
find "$SITES_DIR" -mindepth 1 -maxdepth 1 -type d -mtime +3 -empty -exec rm -rf {} + 2>/dev/null || true
CLENDEOF
chmod 755 "$INSTALL_DIR/bin/preview-cleanup.sh"

cat > /etc/systemd/system/preview-cleanup.service <<'SVCEOF'
[Unit]
Description=Cleanup expired preview sites

[Service]
Type=oneshot
Environment=SITES_DIR=/var/www/sites
ExecStart=/opt/preview-publish/bin/preview-cleanup.sh
SVCEOF

cat > /etc/systemd/system/preview-cleanup.timer <<'TMREOF'
[Unit]
Description=Daily cleanup of expired preview sites

[Timer]
OnCalendar=daily
Persistent=true
RandomizedDelaySec=1h

[Install]
WantedBy=timers.target
TMREOF

systemctl daemon-reload
systemctl enable --now preview-cleanup.timer

# ---------- 6. 启动服务 ----------
echo "==> [5/7] 构建并启动（首次构建约 2-5 分钟）"
cd "$INSTALL_DIR"
$COMPOSE --env-file deploy/.env -f deploy/docker-compose.yml up -d --build

echo "==> [6/7] 等待服务就绪..."
for i in $(seq 1 15); do
  curl -fsS --max-time 3 "http://127.0.0.1:8787/api/health" >/dev/null 2>&1 && break
  sleep 2
done

# ---------- 7. 自检与输出 ----------
echo "==> [7/7] 自检"
$COMPOSE --env-file deploy/.env -f deploy/docker-compose.yml ps
echo ""
echo "    API 健康:  $(curl -fsS --max-time 5 http://127.0.0.1:8787/api/health 2>/dev/null || echo '未映射宿主机端口或仍在启动，可稍后在管理台验证')"
echo ""

if [[ "$TARGET" == "caddy" ]]; then
echo "=============================================="
echo "  ✅ 部署完成（独立 Caddy 模式）"
echo "=============================================="
echo "  管理台:    https://$DOMAIN/"
echo "  发布令牌:  $PUBLISH_TOKEN"
echo "  站点目录:  $SITES_DIR"
echo "  服务目录:  $INSTALL_DIR"
echo ""
echo "  发布方式 1 — 浏览器: 打开管理台，拖入 zip 即得预览链接"
echo "  发布方式 2 — 命令行 (本机 PowerShell):"
echo "    .\\bin\\preview.ps1 -Path .\\dist -Vps root@本机IP -Domain $DOMAIN"
echo "  发布方式 3 — API:"
echo "    curl -X POST https://$DOMAIN/api/publish \\"
echo "      -H \"x-publish-token: $PUBLISH_TOKEN\" -F \"file=@dist.zip\""
echo ""
echo "  DNS 检查:  dig +short test123.$DOMAIN   应返回 $VPS_IP"
echo "  证书日志:  cd $INSTALL_DIR && $COMPOSE --env-file deploy/.env -f deploy/docker-compose.yml logs caddy | tail -20"
elif [[ "$TARGET" == "1panel" ]]; then
echo "=============================================="
echo "  ✅ 后端部署完成（1Panel 模式）"
echo "=============================================="
echo "  发布令牌:   $PUBLISH_TOKEN"
echo "  反代上游:   $PROXY_UPSTREAM"
echo "  站点目录:   $SITES_DIR"
echo ""
echo "  ▶ 接下来在 1Panel 面板做 3 步（约 2 分钟）:"
echo ""
echo "  1) 网站 → 创建网站 → 反向代理"
echo "       主域名:    $DOMAIN"
echo "       其他域名:  *.$DOMAIN        （1Panel 支持通配符域名）"
echo "       代理地址:  $PROXY_UPSTREAM"
echo "     创建后进入网站 → 配置文件，确认包含两行（缺则补上）:"
echo "       proxy_set_header Host \$host;"
echo "       client_max_body_size 210m;   # 放行 200MB zip 上传"
echo ""
echo "  2) 该网站 → 证书 → 申请 Let's Encrypt 证书:"
echo "       域名: *.$DOMAIN   （可同时勾选 $DOMAIN）"
echo "       验证方式: DNS-01，选你的 DNS 服务商（Cloudflare/阿里云/DNSPod 均支持）"
echo ""
echo "  3) 安全/防火墙放行 80、443（1Panel 安全页 + 云安全组同步放行）"
echo ""
echo "  ⚠ OpenResty 已占用 80/443，不要再启动 Caddy 版；"
echo "    若之前装过 Caddy 版请先停掉:"
echo "      cd $INSTALL_DIR && $COMPOSE --env-file deploy/.env -f deploy/docker-compose.yml down"
echo "      （或直接 docker rm -f 相关 caddy 容器）"
echo ""
echo "  验证: 浏览器打开 https://$DOMAIN/ 应见管理台"
echo "  发布: 管理台拖 zip，或"
echo "    curl -X POST https://$DOMAIN/api/publish -H \"x-publish-token: $PUBLISH_TOKEN\" -F \"file=@dist.zip\""
else
echo "=============================================="
echo "  ✅ 后端部署完成（上层反代 --edge 模式）"
echo "=============================================="
echo "  发布令牌:   $PUBLISH_TOKEN"
echo "  后端监听:   http://$VPS_IP:8787   （纯 HTTP，TLS 由上层网关处理）"
echo "  站点目录:   $SITES_DIR"
echo ""
echo "  ▶ 让上层网关把 *.$DOMAIN 的流量转发到 http://$VPS_IP:8787，3 个要求:"
echo "     1) proxy_set_header Host \$host;       # 后端按 Host 路由，必须原样透传"
echo "     2) client_max_body_size 210m;          # 放行 200MB zip 上传"
echo "     3) proxy_set_header X-Forwarded-Proto \$scheme;"
echo ""
echo "  上层 nginx 参考片段:"
echo "    server {"
echo "      server_name ~^(?<sub>[a-z0-9-]+)\\.${DOMAIN//./\\.}\$ *.${DOMAIN};"
echo "      client_max_body_size 210m;"
echo "      location / {"
echo "        proxy_pass http://$VPS_IP:8787;"
echo "        proxy_set_header Host \$host;"
echo "        proxy_set_header X-Forwarded-Proto \$scheme;"
echo "      }"
echo "    }"
echo ""
echo "  防火墙: 只对上层网关放行 8787，例如 ufw allow from GW_IP to any port 8787"
echo "  管理台: https://$DASHBOARD_HOST/  （若上层只放行随机子域，把它一并指到本后端）"
echo "  发布测试: 拖 zip 到管理台，或"
echo "    curl -X POST https://$DASHBOARD_HOST/api/publish -H \"x-publish-token: $PUBLISH_TOKEN\" -F \"file=@dist.zip\""
echo "  ⚠ 若上层是 Cloudflare 免费版：上传上限 100MB，需调低服务端 MAX_UPLOAD_MB"
fi
echo "=============================================="
