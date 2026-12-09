import base64
import hashlib
import hmac
import json
import os
import secrets
import struct
import time
import zipfile
from pathlib import Path
from typing import Dict
from urllib.parse import urlencode

from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric.x25519 import X25519PrivateKey, X25519PublicKey
from cryptography.hazmat.primitives.kdf.hkdf import HKDF
from fastapi import FastAPI, HTTPException, Request, Response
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
