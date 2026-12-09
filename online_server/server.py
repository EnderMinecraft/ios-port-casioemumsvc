import base64
import hashlib
import hmac
import json
import os
import re
import secrets
import struct
import subprocess
import sys
import tempfile
import time
import zipfile
from pathlib import Path
from typing import Dict, Optional
from urllib.parse import urlencode

from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric.x25519 import X25519PrivateKey, X25519PublicKey
from cryptography.hazmat.primitives.kdf.hkdf import HKDF
from fastapi import FastAPI, File, Form, HTTPException, Request, Response, UploadFile
from fastapi.responses import HTMLResponse, RedirectResponse
from nacl.bindings import crypto_aead_xchacha20poly1305_ietf_encrypt
from nacl.signing import SigningKey

app = FastAPI(title="nX-U8EmuiOS Online Model API")

MODELS_DIR = Path(os.environ.get("MODELS_DIR", "./online_models"))
MODELS_DIR.mkdir(parents=True, exist_ok=True)

SERVER_KEY_ID = os.environ["SERVER_KEY_ID"]
SERVER_SIGNING_KEY = SigningKey(
    base64.urlsafe_b64decode(os.environ["SERVER_PRIVATE_KEY_B64"] + "==")
)
BUILD_KEY_ID = os.environ.get("BUILD_KEY_ID", "")
BUILD_KEY_BYTES = (
    base64.urlsafe_b64decode(os.environ["BUILD_KEY_B64"] + "==")
    if os.environ.get("BUILD_KEY_B64")
    else b""
)
ADMIN_UPLOAD_TOKEN = os.environ.get("ADMIN_UPLOAD_TOKEN", "").strip()
MAX_UPLOAD_BYTES = int(os.environ.get("MAX_UPLOAD_MB", "100")) * 1024 * 1024
MAX_UNCOMPRESSED_BYTES = int(os.environ.get("MAX_UNCOMPRESSED_MB", "150")) * 1024 * 1024
MAX_ZIP_ENTRIES = 256
MODEL_ID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$")
ADMIN_AUTH_FAILS: Dict[str, list] = {}

# In-memory stores (swap for SQLite/Redis in production)
PENDING_AUTH: Dict[str, dict] = {}
GRANTS: Dict[str, dict] = {}
TOKENS: Dict[str, dict] = {}


def b64url(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode("ascii")


def b64url_decode(text: str) -> bytes:
    pad = "=" * (-len(text) % 4)
    return base64.urlsafe_b64decode(text + pad)


def sha256(data: bytes) -> bytes:
    return hashlib.sha256(data).digest()


def sign_response(request_canonical: str, status: int, content_type: str, body: bytes) -> dict:
    ts = f"{int(time.time()):010d}"
    canonical = "\n".join([
        "CASIOEMU-RESPONSE-V1",
        SERVER_KEY_ID,
        b64url(sha256(request_canonical.encode("utf-8"))),
        str(status),
        content_type,
        ts,
        b64url(sha256(body)),
    ])
    sig = SERVER_SIGNING_KEY.sign(canonical.encode("utf-8")).signature
    return {
        "X-CasioEmu-Server-Key-Id": SERVER_KEY_ID,
        "X-CasioEmu-Server-Timestamp": ts,
        "X-CasioEmu-Server-Signature": b64url(sig),
    }


def signed_json_response(request_canonical: str, payload: dict, status: int = 200) -> Response:
    body = json.dumps(payload, separators=(",", ":")).encode("utf-8")
    ct = "application/json"
    headers = sign_response(request_canonical, status, ct, body)
    return Response(content=body, status_code=status, media_type=ct, headers=headers)


def encrypt_model_envelope(device_id: str, wrap_public_b64: str, model_id: str, archive_bytes: bytes) -> bytes:
    wrap_pub_bytes = b64url_decode(wrap_public_b64)
    wrap_key_id = b64url(sha256(wrap_pub_bytes))
    # Client computes wrap_key_id = b64url(sha256(wrap_public_b64.encode()))
    wrap_key_id = b64url(sha256(wrap_public_b64.encode("utf-8")))

    ephemeral_sk = X25519PrivateKey.generate()
    ephemeral_pk_bytes = ephemeral_sk.public_key().public_bytes(
        encoding=serialization.Encoding.Raw,
        format=serialization.PublicFormat.Raw,
    )
    shared = ephemeral_sk.exchange(X25519PublicKey.from_public_bytes(wrap_pub_bytes))

    salt = os.urandom(32)
    nonce = os.urandom(24)
    info = b"WebCalcEmu online model v1\x00" + device_id.encode("utf-8") + b"\x00" + model_id.encode("utf-8")
    key = HKDF(algorithm=hashes.SHA256(), length=32, salt=salt, info=info).derive(shared)

    header_obj = {
        "version": 1,
        "algorithm": "X25519-HKDF-SHA256+XCHACHA20-POLY1305",
        "modelId": model_id,
        "recipientKeyId": wrap_key_id,
        "deviceId": device_id,
        "ephemeralPublicKey": b64url(ephemeral_pk_bytes),
        "salt": b64url(salt),
        "nonce": b64url(nonce),
        "archiveSha256": b64url(sha256(archive_bytes)),
    }
    header_bytes = json.dumps(header_obj, separators=(",", ":")).encode("utf-8")
    ciphertext_and_mac = crypto_aead_xchacha20poly1305_ietf_encrypt(
        archive_bytes, header_bytes, nonce, key
    )
    return b"WCEMDL01" + struct.pack("<I", len(header_bytes)) + header_bytes + ciphertext_and_mac


HARDWARE_STARTUP_FILTERS = {
    3: "ESP",
    4: "CWX",
    5: "CWII",
    6: "Fx5800p",
    7: "TI",
    8: "SolarII",
    9: "EPS6800",
    10: "EPS6009",
    11: "EPS9500",
    12: "EPS6800_W192",
    13: "TI MV",
}


def read_model_metadata(archive_path: Path, model_id: str) -> dict:
    meta = {
        "name": model_id.replace("_", " "),
        "modelType": "nX-U8",
        "realHardware": True,
        "sampleRom": False,
    }
    try:
        with zipfile.ZipFile(archive_path, "r") as zf:
            config_name = next(
                (n for n in zf.namelist() if n == "config.json" or n.endswith("/config.json")),
                None,
            )
            if not config_name:
                return meta
            cfg = json.loads(zf.read(config_name).decode("utf-8"))
            if not isinstance(cfg, dict):
                return meta
            if isinstance(cfg.get("model_name"), str) and cfg["model_name"].strip():
                meta["name"] = cfg["model_name"].strip()
            hw_id = cfg.get("hardware_id")
            if isinstance(hw_id, int) and hw_id in HARDWARE_STARTUP_FILTERS:
                meta["modelType"] = HARDWARE_STARTUP_FILTERS[hw_id]
            if "real_hardware" in cfg:
                meta["realHardware"] = bool(cfg["real_hardware"])
            if "is_sample_rom" in cfg:
                meta["sampleRom"] = bool(cfg["is_sample_rom"])
    except Exception:
        pass
    return meta


def discover_models():
    """Reads *.zip / *.package / *.casioemu files from MODELS_DIR."""
    entries = []
    for f in sorted(MODELS_DIR.iterdir()):
        if f.is_file() and f.suffix.lower() in {".zip", ".package"}:
            model_id = f.stem
            meta = read_model_metadata(f, model_id)
            entries.append({
                "id": model_id,
                "name": meta["name"],
                "modelType": meta["modelType"],
                "realHardware": meta["realHardware"],
                "sampleRom": meta["sampleRom"],
                "_path": f,
            })
    return entries


@app.post("/emu/api")
async def emu_api(request: Request):
    raw_body = await request.body()
    ts = request.headers.get("x-casioemu-timestamp", "")
    nonce = request.headers.get("x-casioemu-nonce", "")
    key_id = request.headers.get("x-casioemu-key-id", "")
    build_sig = request.headers.get("x-casioemu-signature", "")

    request_canonical = "\n".join(["POST", "/emu/api", ts, nonce, b64url(sha256(raw_body))])

    if BUILD_KEY_ID and BUILD_KEY_BYTES:
        expected_sig = b64url(hmac.new(BUILD_KEY_BYTES, request_canonical.encode("utf-8"), hashlib.sha256).digest())
        if key_id != BUILD_KEY_ID or not hmac.compare_digest(build_sig, expected_sig):
            return signed_json_response(request_canonical, {"error": "Invalid build signature"}, status=401)

    data = json.loads(raw_body.decode("utf-8"))
    action = data.get("action", "")

    if action == "auth-start":
        auth_pub = data["auth_public_key"]
        wrap_pub = data["wrap_public_key"]
        redirect_uri = data.get("redirect_uri", "u8emu://online-auth")
        device_id = b64url(sha256(f"{auth_pub}.{wrap_pub}".encode("utf-8")))
        device_code = secrets.token_urlsafe(16)
        PENDING_AUTH[device_code] = {
            "device_id": device_id,
            "auth_pub": auth_pub,
            "wrap_pub": wrap_pub,
            "redirect_uri": redirect_uri,
        }
        base_url = str(request.base_url).rstrip("/")
        verification_uri = f"{base_url}/auth?{urlencode({'code': device_code})}"
        return signed_json_response(request_canonical, {
            "device_id": device_id,
            "device_code": device_code,
            "verification_uri": verification_uri,
        })

    if action == "auth-poll":
        grant = data.get("approval_grant", "")
        info = GRANTS.pop(grant, None)
        if not info:
            return signed_json_response(request_canonical, {"error": "invalid_grant"}, status=401)
        token = secrets.token_urlsafe(32)
        TOKENS[token] = info
        return signed_json_response(request_canonical, {
            "device_id": info["device_id"],
            "access_token": token,
        })

    # Authenticated endpoints
    auth_header = request.headers.get("authorization", "")
    token = auth_header.removeprefix("Bearer ").strip()
    session = TOKENS.get(token)
    if not session:
        return signed_json_response(request_canonical, {"error": "unauthorized"}, status=401)

    if action == "device-revoke":
        TOKENS.pop(token, None)
        return signed_json_response(request_canonical, {"ok": True})

    if action == "list":
        models = [
            {k: v for k, v in m.items() if k != "_path"}
            for m in discover_models()
        ]
        return signed_json_response(request_canonical, {"models": models})

    if action == "export":
        model_id = data.get("model", "")
        match = next((m for m in discover_models() if m["id"] == model_id), None)
        if not match:
            return signed_json_response(request_canonical, {"error": "model_not_found"}, status=404)
        archive_bytes = match["_path"].read_bytes()
        envelope = encrypt_model_envelope(session["device_id"], session["wrap_pub"], model_id, archive_bytes)
        ct = "application/vnd.webcalcemu.model-encrypted"
        headers = sign_response(request_canonical, 200, ct, envelope)
        return Response(content=envelope, status_code=200, media_type=ct, headers=headers)

    return signed_json_response(request_canonical, {"error": "unknown_action"}, status=400)


@app.get("/auth", response_class=HTMLResponse)
async def auth_page(code: str):
    pending = PENDING_AUTH.get(code)
    if not pending:
        raise HTTPException(status_code=404, detail="Invalid or expired code")
    return f"""<!doctype html>
<html>
<body style="font-family: -apple-system, sans-serif; padding: 2rem; text-align: center;">
  <h2>Authorize nX-U8EmuiOS</h2>
  <p>Approve this device to access your online models.</p>
  <form method="post" action="/auth/approve?code={code}">
    <button type="submit" style="font-size: 1.1rem; padding: 0.75rem 1.5rem;">Approve Device</button>
  </form>
</body>
</html>"""


@app.post("/auth/approve")
async def auth_approve(code: str):
    pending = PENDING_AUTH.pop(code, None)
    if not pending:
        raise HTTPException(status_code=404, detail="Invalid or expired code")
    grant = secrets.token_urlsafe(24)
    GRANTS[grant] = pending
    sep = "&" if "?" in pending["redirect_uri"] else "?"
    return RedirectResponse(url=f"{pending['redirect_uri']}{sep}{urlencode({'approval_grant': grant})}", status_code=302)


# --- Admin Web / CLI Upload & Management ---

def _client_ip(request: Request) -> str:
    return request.client.host if request.client else "unknown"


def require_admin_token(request: Request) -> None:
    if not ADMIN_UPLOAD_TOKEN:
        raise HTTPException(
            status_code=503,
            detail="Remote upload is disabled (ADMIN_UPLOAD_TOKEN is not set).",
        )
    ip = _client_ip(request)
    now = time.time()
    fails = [t for t in ADMIN_AUTH_FAILS.get(ip, []) if now - t < 60.0]
    ADMIN_AUTH_FAILS[ip] = fails
    if len(fails) >= 5:
        raise HTTPException(status_code=429, detail="Too many invalid token attempts. Try again in 60s.")

    auth_header = request.headers.get("authorization", "")
    token = auth_header.removeprefix("Bearer ").strip() if auth_header.startswith("Bearer ") else ""
    if not token:
        token = request.headers.get("x-admin-token", "").strip()

    if not token or not hmac.compare_digest(token, ADMIN_UPLOAD_TOKEN):
        fails.append(now)
        ADMIN_AUTH_FAILS[ip] = fails
        raise HTTPException(status_code=401, detail="Invalid or missing admin token.")


def sanitize_model_id(raw_id: str) -> str:
    cleaned = Path(raw_id).stem if "." in raw_id else raw_id
    cleaned = cleaned.strip()
    if not MODEL_ID_RE.match(cleaned) or cleaned in {".", ".."}:
        raise HTTPException(
            status_code=400,
            detail="Invalid model_id. Use 1-64 chars: letters, digits, '.', '_', '-'.",
        )
    return cleaned


def resolve_model_dest(model_id: str, ext: str) -> Path:
    dest = (MODELS_DIR / f"{model_id}{ext}").resolve()
    if dest.parent != MODELS_DIR.resolve():
        raise HTTPException(status_code=400, detail="Invalid destination path.")
    return dest


async def stream_upload_to_file(upload: UploadFile, dest_path: Path, max_bytes: int) -> int:
    total = 0
    with open(dest_path, "wb") as f:
        while True:
            chunk = await upload.read(65536)
            if not chunk:
                break
            total += len(chunk)
            if total > max_bytes:
                raise HTTPException(
                    status_code=413,
                    detail=f"Upload exceeds {max_bytes // (1024 * 1024)} MB limit.",
                )
            f.write(chunk)
    return total


def inspect_zip_safety(zf: zipfile.ZipFile) -> list:
    infos = zf.infolist()
    if not infos:
        raise HTTPException(status_code=400, detail="Uploaded archive is empty.")
    if len(infos) > MAX_ZIP_ENTRIES:
        raise HTTPException(status_code=400, detail=f"Archive has too many entries (max {MAX_ZIP_ENTRIES}).")

    total_uncompressed = 0
    for info in infos:
        name = info.filename
        if name.startswith("/") or name.startswith("\\"):
            raise HTTPException(status_code=400, detail=f"Absolute path not allowed in zip: {name}")
        parts = Path(name).parts
        if ".." in parts:
            raise HTTPException(status_code=400, detail=f"Path traversal not allowed in zip: {name}")
        mode = (info.external_attr >> 16) & 0o170000
        if mode == 0o120000:
            raise HTTPException(status_code=400, detail=f"Symlinks not allowed in zip: {name}")
        if info.file_size < 0:
            raise HTTPException(status_code=400, detail="Invalid zip entry size.")
        total_uncompressed += info.file_size
        if total_uncompressed > MAX_UNCOMPRESSED_BYTES:
            raise HTTPException(
                status_code=413,
                detail=f"Uncompressed archive exceeds {MAX_UNCOMPRESSED_BYTES // (1024 * 1024)} MB limit.",
            )
    return infos


def validate_converted_archive(zip_path: Path) -> dict:
    if not zipfile.is_zipfile(zip_path):
        raise HTTPException(status_code=400, detail="File is not a valid ZIP archive.")
    with zipfile.ZipFile(zip_path, "r") as zf:
        infos = inspect_zip_safety(zf)
        by_name = {info.filename: info for info in infos if not info.is_dir()}

        def find_entry(target: str) -> Optional[zipfile.ZipInfo]:
            if target in by_name:
                return by_name[target]
            for name, info in by_name.items():
                if name.endswith(f"/{target}"):
                    return info
            return None

        cfg_info = find_entry("config.json")
        if not cfg_info:
            raise HTTPException(status_code=400, detail="Converted archive missing config.json.")
        if cfg_info.file_size > 1024 * 1024:
            raise HTTPException(status_code=400, detail="config.json exceeds 1 MB limit.")
        try:
            cfg = json.loads(zf.read(cfg_info.filename).decode("utf-8"))
        except Exception:
            raise HTTPException(status_code=400, detail="config.json is not valid UTF-8 JSON.")
        if not isinstance(cfg, dict):
            raise HTTPException(status_code=400, detail="config.json must be a JSON object.")

        if not find_entry("rom.bin"):
            raise HTTPException(status_code=400, detail="Converted archive missing rom.bin.")
        if not find_entry("board.svg"):
            raise HTTPException(status_code=400, detail="Converted archive missing board.svg.")
        if not (find_entry("face.svg") or find_entry("face.png")):
            raise HTTPException(status_code=400, detail="Converted archive missing face.svg or face.png.")
        return cfg


def safe_extract_zip(zf: zipfile.ZipFile, dest_dir: Path) -> None:
    infos = inspect_zip_safety(zf)
    dest_root = dest_dir.resolve()
    for info in infos:
        rel = Path(info.filename)
        target = (dest_root / rel).resolve()
        if target != dest_root and dest_root not in target.parents:
            raise HTTPException(status_code=400, detail=f"Unsafe zip entry path: {info.filename}")
        if info.is_dir():
            target.mkdir(parents=True, exist_ok=True)
        else:
            target.parent.mkdir(parents=True, exist_ok=True)
            with zf.open(info, "r") as src, open(target, "wb") as dst:
                while True:
                    buf = src.read(65536)
                    if not buf:
                        break
                    dst.write(buf)


def convert_raw_zip(
    raw_zip_path: Path,
    out_zip_path: Path,
    status_preset: str = "",
    face_path: Optional[Path] = None,
) -> None:
    convert_script = Path(__file__).resolve().parent / "convert_model.py"
    if not convert_script.exists():
        raise HTTPException(status_code=500, detail="convert_model.py not found on server.")

    with tempfile.TemporaryDirectory(prefix="casioemu_conv_") as tmpdir:
        work_dir = Path(tmpdir)
        with zipfile.ZipFile(raw_zip_path, "r") as zf:
            safe_extract_zip(zf, work_dir)

        if (work_dir / "config.bin").is_file():
            model_dir = work_dir
        else:
            candidates = [
                p.parent for p in work_dir.rglob("config.bin")
                if p.is_file() and "__MACOSX" not in p.parts
            ]
            if len(candidates) != 1:
                raise HTTPException(
                    status_code=400,
                    detail="Raw archive must contain exactly one config.bin.",
                )
            model_dir = candidates[0]

        cmd = [sys.executable, str(convert_script), str(model_dir), "-o", str(out_zip_path)]
        if status_preset in {"cwi", "cwii", "es"}:
            cmd.append(f"--{status_preset}")
        if face_path is not None:
            cmd.extend(["--face", str(face_path)])
        else:
            for auto_face in ("face.svg", "face.png"):
                candidate = model_dir / auto_face
                if candidate.is_file():
                    cmd.extend(["--face", str(candidate)])
                    break

        try:
            proc = subprocess.run(
                cmd,
                capture_output=True,
                text=True,
                timeout=30,
                shell=False,
            )
        except subprocess.TimeoutExpired:
            raise HTTPException(status_code=504, detail="Model conversion timed out.")

        if proc.returncode != 0 or not out_zip_path.is_file():
            err = (proc.stderr or proc.stdout or "Unknown conversion error").strip()
            raise HTTPException(status_code=400, detail=f"convert_model.py failed: {err[:400]}")


@app.get("/upload", response_class=HTMLResponse)
async def upload_page():
    if not ADMIN_UPLOAD_TOKEN:
        return HTMLResponse(
            "<h2>Remote upload is disabled</h2><p>Set <code>ADMIN_UPLOAD_TOKEN</code> on the server to enable.</p>",
            status_code=503,
        )
    return """<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>nX-U8EmuiOS Model Manager</title>
<style>
  :root { color-scheme: light dark; font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif; }
  body { max-width: 780px; margin: 2rem auto; padding: 0 1rem; line-height: 1.5; }
  .card { border: 1px solid #8884; border-radius: 12px; padding: 1.25rem; margin-bottom: 1.25rem; }
  label { display: block; font-weight: 600; margin-top: 0.75rem; font-size: 0.9rem; }
  input[type="text"], input[type="password"], select { width: 100%; box-sizing: border-box; padding: 0.5rem 0.65rem; margin-top: 0.25rem; border-radius: 8px; border: 1px solid #8886; }
  .row { display: grid; grid-template-columns: 1fr 1fr; gap: 0.75rem; }
  button { margin-top: 1rem; padding: 0.55rem 1rem; border-radius: 8px; border: 0; background: #0a84ff; color: #fff; font-weight: 600; cursor: pointer; }
  button.danger { background: #d70015; margin-top: 0; padding: 0.35rem 0.7rem; font-size: 0.85rem; }
  button.secondary { background: #666; }
  table { width: 100%; border-collapse: collapse; margin-top: 0.75rem; font-size: 0.9rem; }
  th, td { text-align: left; padding: 0.5rem; border-bottom: 1px solid #8883; }
  #status { margin-top: 0.75rem; font-weight: 600; white-space: pre-wrap; }
  .muted { opacity: 0.75; font-size: 0.85rem; }
</style>
</head>
<body>
  <h2>nX-U8EmuiOS Online Model Manager</h2>
  <div class="card">
    <label for="token">Admin Upload Token</label>
    <input id="token" type="password" placeholder="ADMIN_UPLOAD_TOKEN" autocomplete="off">
    <button type="button" class="secondary" id="loadBtn">Load Server Models</button>
  </div>

  <div class="card">
    <h3 style="margin-top:0">Upload Model</h3>
    <p class="muted">Accepts pre-converted <code>.zip</code> / <code>.package</code> or raw <code>config.bin</code> model <code>.zip</code> (auto-converted via <code>convert_model.py</code>).</p>
    <form id="uploadForm">
      <label for="file">Model Archive (.zip or .package)</label>
      <input id="file" type="file" accept=".zip,.package" required>
      <div class="row">
        <div>
          <label for="modelId">Model ID (optional)</label>
          <input id="modelId" type="text" placeholder="e.g. fx580d">
        </div>
        <div>
          <label for="preset">Status Bar Preset (raw config.bin only)</label>
          <select id="preset">
            <option value="">Auto (trace interface.png)</option>
            <option value="cwi">ClassWiz I (--cwi)</option>
            <option value="cwii">ClassWiz II (--cwii)</option>
            <option value="es">ES Plus (--es)</option>
          </select>
        </div>
      </div>
      <label for="face">External Face SVG/PNG (optional, raw config.bin only)</label>
      <input id="face" type="file" accept=".svg,.png">
      <label style="font-weight:400"><input id="overwrite" type="checkbox"> Overwrite if model ID already exists</label>
      <button type="submit">Upload Model</button>
    </form>
    <div id="status"></div>
  </div>

  <div class="card">
    <h3 style="margin-top:0">Server Models</h3>
    <table>
      <thead><tr><th>ID</th><th>Name</th><th>Type</th><th>Size</th><th>Action</th></tr></thead>
      <tbody id="modelsBody"><tr><td colspan="5" class="muted">Enter token and click Load Server Models.</td></tr></tbody>
    </table>
  </div>

<script>
const tokenEl = document.getElementById("token");
const statusEl = document.getElementById("status");
const modelsBody = document.getElementById("modelsBody");
tokenEl.value = sessionStorage.getItem("casioemu_admin_token") || "";
tokenEl.addEventListener("input", () => sessionStorage.setItem("casioemu_admin_token", tokenEl.value));

document.getElementById("file").addEventListener("change", (e) => {
  const f = e.target.files[0];
  const idEl = document.getElementById("modelId");
  if (f && !idEl.value.trim()) {
    idEl.value = f.name.replace(/\.(zip|package)$/i, "");
  }
});

function authHeaders() {
  return { "Authorization": "Bearer " + tokenEl.value.trim() };
}

async function loadModels() {
  statusEl.textContent = "";
  const res = await fetch("/admin/models", { headers: authHeaders() });
  const data = await res.json().catch(() => ({}));
  if (!res.ok) {
    statusEl.textContent = "Error: " + (data.detail || res.statusText);
    return;
  }
  modelsBody.replaceChildren();
  if (!data.models || data.models.length === 0) {
    const tr = document.createElement("tr");
    const td = document.createElement("td");
    td.colSpan = 5;
    td.textContent = "No models on server.";
    tr.appendChild(td);
    modelsBody.appendChild(tr);
    return;
  }
  for (const m of data.models) {
    const tr = document.createElement("tr");
    for (const val of [m.id, m.name, m.modelType, (m.sizeBytes / 1048576).toFixed(2) + " MB"]) {
      const td = document.createElement("td");
      td.textContent = String(val);
      tr.appendChild(td);
    }
    const tdAct = document.createElement("td");
    const btn = document.createElement("button");
    btn.className = "danger";
    btn.textContent = "Delete";
    btn.onclick = async () => {
      if (!confirm("Delete model '" + m.id + "'?")) return;
      const dRes = await fetch("/admin/models/" + encodeURIComponent(m.id), {
        method: "DELETE",
        headers: authHeaders(),
      });
      const dData = await dRes.json().catch(() => ({}));
      statusEl.textContent = dRes.ok ? ("Deleted " + m.id) : ("Delete failed: " + (dData.detail || dRes.statusText));
      if (dRes.ok) loadModels();
    };
    tdAct.appendChild(btn);
    tr.appendChild(tdAct);
    modelsBody.appendChild(tr);
  }
}

document.getElementById("loadBtn").addEventListener("click", loadModels);

document.getElementById("uploadForm").addEventListener("submit", async (e) => {
  e.preventDefault();
  const fileInput = document.getElementById("file");
  if (!fileInput.files[0]) return;
  statusEl.textContent = "Uploading...";
  const fd = new FormData();
  fd.append("file", fileInput.files[0]);
  const modelId = document.getElementById("modelId").value.trim();
  if (modelId) fd.append("model_id", modelId);
  fd.append("overwrite", document.getElementById("overwrite").checked ? "true" : "false");
  const preset = document.getElementById("preset").value;
  if (preset) fd.append("status_preset", preset);
  const faceFile = document.getElementById("face").files[0];
  if (faceFile) fd.append("face", faceFile);

  const res = await fetch("/admin/upload", {
    method: "POST",
    headers: authHeaders(),
    body: fd,
  });
  const data = await res.json().catch(() => ({}));
  if (!res.ok) {
    statusEl.textContent = "Upload failed: " + (data.detail || res.statusText);
    return;
  }
  statusEl.textContent = "Saved " + data.id + " (" + (data.converted ? "auto-converted" : "pre-converted") + ", sha256=" + data.sha256.slice(0, 12) + "...)";
  loadModels();
});

if (tokenEl.value.trim()) loadModels();
</script>
</body>
</html>"""


@app.get("/admin/models")
async def admin_list_models(request: Request):
    require_admin_token(request)
    items = []
    for m in discover_models():
        p: Path = m["_path"]
        items.append({
            "id": m["id"],
            "name": m["name"],
            "modelType": m["modelType"],
            "realHardware": m["realHardware"],
            "sampleRom": m["sampleRom"],
            "filename": p.name,
            "sizeBytes": p.stat().st_size,
        })
    return {"models": items}


@app.post("/admin/upload")
async def admin_upload_model(
    request: Request,
    file: UploadFile = File(...),
    model_id: str = Form(""),
    overwrite: bool = Form(False),
    status_preset: str = Form(""),
    face: Optional[UploadFile] = File(None),
):
    require_admin_token(request)

    orig_name = file.filename or "model.zip"
    orig_ext = Path(orig_name).suffix.lower()
    if orig_ext not in {".zip", ".package"}:
        raise HTTPException(status_code=400, detail="Only .zip or .package files are supported.")

    clean_id = sanitize_model_id(model_id if model_id.strip() else orig_name)
    if status_preset and status_preset not in {"cwi", "cwii", "es"}:
        raise HTTPException(status_code=400, detail="Invalid status_preset.")

    with tempfile.TemporaryDirectory(prefix="casioemu_up_") as tmpdir:
        tmp_dir = Path(tmpdir)
        raw_path = tmp_dir / f"upload{orig_ext}"
        await stream_upload_to_file(file, raw_path, MAX_UPLOAD_BYTES)

        if not zipfile.is_zipfile(raw_path):
            raise HTTPException(status_code=400, detail="Uploaded file is not a valid ZIP archive.")

        face_tmp: Optional[Path] = None
        if face is not None and face.filename:
            face_ext = Path(face.filename).suffix.lower()
            if face_ext not in {".svg", ".png"}:
                raise HTTPException(status_code=400, detail="Face override must be .svg or .png.")
            face_tmp = tmp_dir / f"face{face_ext}"
            await stream_upload_to_file(face, face_tmp, 16 * 1024 * 1024)

        with zipfile.ZipFile(raw_path, "r") as zf:
            infos = inspect_zip_safety(zf)
            names = [info.filename for info in infos if not info.is_dir()]

        has_config_json = any(n == "config.json" or n.endswith("/config.json") for n in names)
        has_config_bin = any(n == "config.bin" or n.endswith("/config.bin") for n in names)

        converted = False
        if has_config_json:
            dest_ext = orig_ext
            candidate_zip = raw_path
            validate_converted_archive(candidate_zip)
        elif has_config_bin:
            dest_ext = ".zip"
            candidate_zip = tmp_dir / "converted.zip"
            convert_raw_zip(raw_path, candidate_zip, status_preset=status_preset, face_path=face_tmp)
            validate_converted_archive(candidate_zip)
            converted = True
        else:
            raise HTTPException(
                status_code=400,
                detail="Archive must contain config.json (converted) or config.bin (raw).",
            )

        dest = resolve_model_dest(clean_id, dest_ext)
        other_ext = ".package" if dest_ext == ".zip" else ".zip"
        other_dest = resolve_model_dest(clean_id, other_ext)

        if not overwrite and (dest.exists() or other_dest.exists()):
            raise HTTPException(
                status_code=409,
                detail=f"Model '{clean_id}' already exists. Pass overwrite=true to replace.",
            )

        stage_path = MODELS_DIR / f".tmp_{secrets.token_hex(8)}{dest_ext}"
        try:
            data_bytes = candidate_zip.read_bytes()
            digest = hashlib.sha256(data_bytes).hexdigest()
            stage_path.write_bytes(data_bytes)
            os.replace(stage_path, dest)
            if overwrite and other_dest.exists() and other_dest != dest:
                other_dest.unlink(missing_ok=True)
        finally:
            if stage_path.exists():
                stage_path.unlink(missing_ok=True)

    print(
        f"[ADMIN UPLOAD] ip={_client_ip(request)} id={clean_id} file={dest.name} "
        f"converted={converted} sha256={digest}"
    )
    return {
        "ok": True,
        "id": clean_id,
        "filename": dest.name,
        "converted": converted,
        "sha256": digest,
        "sizeBytes": dest.stat().st_size,
    }


@app.delete("/admin/models/{model_id}")
async def admin_delete_model(request: Request, model_id: str):
    require_admin_token(request)
    clean_id = sanitize_model_id(model_id)
    deleted = []
    for ext in (".zip", ".package"):
        target = resolve_model_dest(clean_id, ext)
        if target.is_file():
            target.unlink()
            deleted.append(target.name)
    if not deleted:
        raise HTTPException(status_code=404, detail=f"Model '{clean_id}' not found.")
    print(f"[ADMIN DELETE] ip={_client_ip(request)} id={clean_id} files={deleted}")
    return {"ok": True, "id": clean_id, "deleted": deleted}
