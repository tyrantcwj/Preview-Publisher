"""随机预览站发布 API + Web 管理台。

GET  /                     管理台页面（dashboard.html）
GET  /api/health           健康检查
GET  /api/sites            站点列表（含大小/过期时间）
POST /api/publish          multipart file=dist.zip [&name=固定名] → {name,url,expires}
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


# ---------- helpers ----------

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


def purge_expired() -> None:
    """回收过期站点（每次列表时顺手清理）。"""
    now = utcnow()
    for meta in SITES.glob("*/.meta.json"):
        try:
            exp = json.loads(meta.read_text(encoding="utf-8")).get("expires")
            if exp and datetime.strptime(exp, "%Y-%m-%dT%H:%M:%SZ").replace(
                    tzinfo=timezone.utc) < now:
                shutil.rmtree(meta.parent, ignore_errors=True)
        except Exception:
            continue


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


# ---------- UI ----------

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


# ---------- API ----------

@app.get("/api/health")
async def health():
    return {"ok": True, "domain": DOMAIN, "token_required": bool(TOKEN),
            "version": local_version()}


@app.get("/api/sites")
async def sites(x_publish_token: str = Header("")):
    auth(x_publish_token)
    purge_expired()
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

    # 安全解包：拒绝绝对路径与 .. 穿越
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
    """on_demand_tls 的 ask 端点：只给已发布站点签证书。"""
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
