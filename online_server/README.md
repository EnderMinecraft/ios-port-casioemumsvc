# Private Online Model Server Setup Guide (nX-U8EmuiOS)

Host your own private Online Mode backend on Windows, macOS, or Linux and connect to it securely from your iPhone/iPad using **Tailscale**-with no port forwarding or public exposure.

---

## 1. Prerequisites
- Python **3.10+**
- [Tailscale](https://www.google.com/search?q=https%3A%2F%2Ftailscale.com%2F) installed and signed into the **same Tailscale account** on both your server PC and your iOS device
- `server.py`, `keygen.py`, `requirements.txt`, and `convert_model.py` in a folder (e.g. `serverapi/`)

Install Python dependencies:

```powershell
pip install -r requirements.txt
```

---

## 2. Generate Your API Keys
Run `keygen.py` once to generate your HMAC build key and Ed25519 server signing keypair:

```powershell
python keygen.py
```

Keep the output open-you will need:
- **Public / Build keys** (4 values) for the app (either via GitHub Actions Secrets when building the `.ipa`, or entered directly in the **Online Models** sheet in `nX-U8EmuiOS`)
- **Private server keys** (`SERVER_PRIVATE_KEY_B64` and `BUILD_KEY_B64`) for `server.py`

---

## 3. Convert Your Models for Online Mode
Online Mode requires ZIP archives containing `config.json`, `board.svg`, `rom.bin`, and `face.svg` (or `face.png`).

Place your existing `config.bin` model folder inside `online_models/` (for example `online_models/fx580d/`), then convert it:

```powershell
# Standard (traces status icons from interface.png)
python convert_model.py .\online_models\fx580d

# With an external vector face.svg and crisp vector status bar preset:
python convert_model.py .\online_models\fx580d --face .\face.svg --cwi
# Other presets: --cwii (ClassWiz II / EY), --es (ES Plus)
```

This creates `online_models\fx580d.zip`. Repeat for any other models you want available in Online Mode.

---

## 4. Start the API Server
Set your environment variables and start `uvicorn`:

**Windows PowerShell:**
```powershell
$env:SERVER_KEY_ID = "server-key-1"
$env:SERVER_PRIVATE_KEY_B64 = "<SERVER_PRIVATE_KEY_B64 from keygen.py>"
$env:BUILD_KEY_ID = "build-key-1"
$env:BUILD_KEY_B64 = "<BUILD_KEY_B64 from keygen.py>"
uvicorn server:app --host 127.0.0.1 --port 8000
```

**macOS / Linux (`bash`/`zsh`):**
```bash
export SERVER_KEY_ID="server-key-1"
export SERVER_PRIVATE_KEY_B64="<SERVER_PRIVATE_KEY_B64 from keygen.py>"
export BUILD_KEY_ID="build-key-1"
export BUILD_KEY_B64="<BUILD_KEY_B64 from keygen.py>"
uvicorn server:app --host 127.0.0.1 --port 8000
```

---

## 5. Expose Privately Over HTTPS with Tailscale (Recommended)
Using **Tailscale Serve** gives your server a private `https://` URL that is only reachable by devices on your Tailscale network-no router port forwarding, no public internet exposure, and valid HTTPS for iOS.

1. Enable **HTTPS Certificates** in your [Tailscale Admin Console](https://www.google.com/search?q=https%3A%2F%2Flogin.tailscale.com%2Fadmin%2Fdns) (**DNS** → **Enable HTTPS**).
2. In a second terminal on your server PC, run:
   ```powershell
   tailscale serve --bg http://127.0.0.1:8000
   ```
3. Note the `https://<your-pc>.<your-tailnet>.ts.net` URL printed by Tailscale.

*(To stop sharing later: `tailscale serve --https=443 off`.)*

---

## 6. Connect from nX-U8EmuiOS on iOS
1. Make sure **Tailscale** is connected on your iPhone/iPad.
2. Open **nX-U8EmuiOS** → **Online Models**.
3. Enter your Tailscale HTTPS URL (e.g., `https://<your-pc>.<your-tailnet>.ts.net`, **without** `/emu/api`).
4. If your `.ipa` was not built with your custom GitHub Actions secrets, fill in the 4 override fields in the sheet:
   - `CASIOEMU_ONLINE_BUILD_KEY_ID` (`build-key-1`)
   - `CASIOEMU_ONLINE_BUILD_KEY_B64`
   - `CASIOEMU_ONLINE_SERVER_KEY_ID` (`server-key-1`)
   - `CASIOEMU_ONLINE_SERVER_PUBLIC_KEY_B64`
5. Tap **Sign In**, approve the device in Safari, and return to the app.
6. Your converted models will appear under **Available Models**-tap any model to download and run it.

---

## Notes
- `server.py` keeps active login tokens in memory; if you restart `uvicorn`, tap **Sign Out** → **Sign In** again in the app.
- Only `.zip` / `.package` files directly inside `online_models/` are listed (unconverted folders are ignored).
