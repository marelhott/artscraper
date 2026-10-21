#!/usr/bin/env python3
"""Pinterest DL — Web GUI  (preview-first workflow)."""
from __future__ import annotations

import json
import os
import queue
import secrets
import hmac
import re
import shlex
import subprocess
import sys
import threading
import time
import uuid
import webbrowser
from pathlib import Path
from tempfile import TemporaryDirectory
from typing import Any, Dict, List, Optional, Tuple
from zipfile import ZIP_DEFLATED, ZipFile

import requests
from flask import Flask, Response, jsonify, render_template, request, send_file, redirect


def _load_dotenv() -> None:
    """Load KEY=VALUE pairs from a local .env file into os.environ.

    Dependency-free. Only sets keys that are not already defined. Used to keep
    secrets (e.g. GOOGLE_CSE_API_KEY / GOOGLE_CSE_CX) out of the repository.
    """
    env_path = Path(__file__).resolve().parent / ".env"
    if not env_path.exists():
        return
    for raw in env_path.read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, _, value = line.partition("=")
        key = key.strip()
        value = value.strip().strip('"').strip("'")
        if key:
            os.environ.setdefault(key, value)


_load_dotenv()


from pinterest_dl import PinterestDL
from pinterest_dl.domain.media import PinterestMedia
from pinterest_dl.scrapers import operations

CLOUD_MODE = any(
    os.getenv(name)
    for name in ("RAILWAY_ENVIRONMENT", "RAILWAY_PROJECT_ID", "RAILWAY_SERVICE_ID")
)
LOCAL_APP_ROOT = Path.home() / ".pinterest-dl-app"
APP_ROOT = Path(
    os.getenv(
        "PINTEREST_DL_APP_ROOT",
        "/tmp/pinterest-dl-app" if CLOUD_MODE else str(LOCAL_APP_ROOT),
    )
)
APP_ROOT.mkdir(parents=True, exist_ok=True, mode=0o700)
APP_ROOT.chmod(0o700)
os.umask(0o077)
PLAYWRIGHT_BROWSERS_PATH = str(
    Path(os.getenv("PLAYWRIGHT_BROWSERS_PATH", str(APP_ROOT / "playwright-browsers")))
)
os.environ.setdefault("PLAYWRIGHT_BROWSERS_PATH", PLAYWRIGHT_BROWSERS_PATH)
SSE_PING_INTERVAL = int(os.getenv("PINTEREST_DL_SSE_PING_INTERVAL", "10"))
AUTO_LOGIN_WAIT = int(os.getenv("PINTEREST_DL_AUTO_LOGIN_WAIT", "20"))
DEFAULT_OUTPUT = os.getenv(
    "PINTEREST_DL_OUTPUT_DIR",
    str((APP_ROOT / "downloads") if CLOUD_MODE else (Path.home() / "Downloads" / "pinterest-dl")),
)
COOKIES_FILE = os.getenv("PINTEREST_DL_COOKIES_FILE", str(APP_ROOT / "cookies.json"))
PINTEREST_DL_CMD = os.getenv("PINTEREST_DL_CMD", f"{sys.executable} -m pinterest_dl.cli")
SETTINGS_FILE = APP_ROOT / "settings.json"
KEYCHAIN_SERVICE = os.getenv("PINTEREST_DL_KEYCHAIN_SERVICE", "pinterest-dl")
SERVER_PINTEREST_EMAIL = os.getenv("PINTEREST_EMAIL", "").strip()
SERVER_PINTEREST_PASSWORD = os.getenv("PINTEREST_PASSWORD", "")
SINGLE_USER_MODE = os.getenv("PINTEREST_SINGLE_USER_MODE", "").lower() in {
    "1",
    "true",
    "yes",
    "on",
} or bool(SERVER_PINTEREST_EMAIL and SERVER_PINTEREST_PASSWORD)

app = Flask(__name__)

# A per-user capability shared with the native client. Never expose it in URLs.
TOKEN_FILE = APP_ROOT / "backend-token"
try:
    fd = os.open(TOKEN_FILE, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
except FileExistsError:
    TOKEN_FILE.chmod(0o600)
else:
    with os.fdopen(fd, "w") as handle:
        handle.write(secrets.token_urlsafe(32))
BACKEND_TOKEN = TOKEN_FILE.read_text().strip()
if len(BACKEND_TOKEN) < 32:
    raise RuntimeError("Invalid backend token file")
for private_file in (Path(COOKIES_FILE), SETTINGS_FILE):
    if private_file.exists():
        private_file.chmod(0o600)
# Remove legacy plaintext credentials at startup; passwords only belong in Keychain.
if SETTINGS_FILE.exists():
    try:
        settings = json.loads(SETTINGS_FILE.read_text())
    except (ValueError, OSError):
        settings = {}
    if isinstance(settings, dict) and "saved_password" in settings:
        settings.pop("saved_password")
        SETTINGS_FILE.write_text(json.dumps(settings, indent=2))


@app.before_request
def require_local_token():
    # Host validation also rejects DNS rebinding. No cross-origin browser calls.
    host = request.host.split(":")[0]
    if host not in {"127.0.0.1", "localhost", "[::1]"}:
        return jsonify({"error": "Local access only"}), 403
    origin = request.headers.get("Origin")
    if origin and origin != request.host_url.rstrip("/"):
        return jsonify({"error": "Cross-origin access denied"}), 403
    if request.path == "/auth" and request.method == "POST":
        token = request.form.get("token", "")
        if not hmac.compare_digest(token, BACKEND_TOKEN):
            return jsonify({"error": "Unauthorized"}), 401
        response = redirect("/")
        response.set_cookie("artscraper_session", BACKEND_TOKEN, httponly=True, samesite="Strict")
        return response
    token = request.headers.get("Authorization", "").removeprefix("Bearer ")
    cookie = request.cookies.get("artscraper_session", "")
    if hmac.compare_digest(token, BACKEND_TOKEN) or hmac.compare_digest(cookie, BACKEND_TOKEN):
        return None
    if request.path == "/":
        return ('<meta charset="utf-8"><title>ArtScraper</title>'
                '<form method="post" action="/auth"><label>Lokální token '
                '<input name="token" type="password" required></label>'
                '<button>Připojit</button><p>Token je v ~/.pinterest-dl-app/backend-token.</p></form>')
    return jsonify({"error": "Unauthorized"}), 401


@app.route("/auth", methods=["POST"])
def authenticate_browser():
    return redirect("/")


# preview_cache[job_id] = list of serialised PinterestMedia dicts
_preview_cache: dict[str, List[dict]] = {}
# job_id -> {queue, status, proc?}
_jobs: dict[str, dict] = {}


def _job_log(q: queue.Queue[dict], text: str) -> None:
    q.put({"type": "log", "text": text})


def _ensure_playwright_browser(q: queue.Queue[dict]) -> None:
    browser_dir = Path(PLAYWRIGHT_BROWSERS_PATH)
    if browser_dir.exists() and any(browser_dir.iterdir()):
        return

    _job_log(q, "Instaluji headless Chromium pro automaticke prihlaseni…")
    result = subprocess.run(
        [sys.executable, "-m", "playwright", "install", "--only-shell", "chromium"],
        capture_output=True,
        text=True,
        env={**os.environ, "PLAYWRIGHT_BROWSERS_PATH": PLAYWRIGHT_BROWSERS_PATH},
    )
    if result.stdout.strip():
        for line in result.stdout.splitlines()[-10:]:
            _job_log(q, line)
    if result.returncode != 0:
        stderr = result.stderr.strip() or "Playwright browser install selhal."
        raise RuntimeError(stderr)


def _cookies_authenticated(cookies: list[dict]) -> bool:
    for cookie in cookies:
        if cookie.get("name") == "_auth":
            return cookie.get("value") == "1"
    return False


def _load_settings() -> dict:
    if not SETTINGS_FILE.exists():
        return {}
    try:
        with open(SETTINGS_FILE, "r", encoding="utf-8") as handle:
            data = json.load(handle)
        return data if isinstance(data, dict) else {}
    except Exception:
        return {}


def _save_settings(data: dict) -> None:
    SETTINGS_FILE.parent.mkdir(parents=True, exist_ok=True)
    with os.fdopen(os.open(SETTINGS_FILE, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "w", encoding="utf-8") as handle:
        os.fchmod(handle.fileno(), 0o600)
        data = {key: value for key, value in data.items() if key != "saved_password"}
        json.dump(data, handle, indent=2)


def _remember_email(email: str) -> None:
    settings = _load_settings()
    settings["saved_email"] = email.strip()
    _save_settings(settings)


def _forget_email() -> None:
    settings = _load_settings()
    settings.pop("saved_email", None)
    settings.pop("saved_password", None)
    _save_settings(settings)


def _saved_email() -> str:
    return str(_load_settings().get("saved_email", "")).strip()


def _save_password_to_keychain(email: str, password: str) -> None:
    if sys.platform != "darwin" or not email or not password:
        return
    subprocess.run(
        [
            "security",
            "add-generic-password",
            "-a",
            email,
            "-s",
            KEYCHAIN_SERVICE,
            "-w",
            password,
            "-U",
        ],
        capture_output=True,
        text=True,
        check=True,
    )


def _read_password_from_keychain(email: str) -> str:
    if sys.platform != "darwin" or not email:
        return ""
    result = subprocess.run(
        [
            "security",
            "find-generic-password",
            "-a",
            email,
            "-s",
            KEYCHAIN_SERVICE,
            "-w",
        ],
        capture_output=True,
        text=True,
    )
    if result.returncode != 0:
        return ""
    return result.stdout.strip()


def _delete_password_from_keychain(email: str) -> None:
    if sys.platform != "darwin" or not email:
        return
    subprocess.run(
        [
            "security",
            "delete-generic-password",
            "-a",
            email,
            "-s",
            KEYCHAIN_SERVICE,
        ],
        capture_output=True,
        text=True,
    )


def _credential_available() -> bool:
    if SINGLE_USER_MODE and SERVER_PINTEREST_EMAIL and SERVER_PINTEREST_PASSWORD:
        return True
    email = _saved_email()
    if not email:
        return False
    if sys.platform == "darwin" and not CLOUD_MODE:
        return bool(_read_password_from_keychain(email))
    return False


def _load_cookies() -> list[dict]:
    if not Path(COOKIES_FILE).exists():
        return []
    try:
        with open(COOKIES_FILE, "r", encoding="utf-8") as handle:
            payload = json.load(handle)
        return payload if isinstance(payload, list) else []
    except Exception:
        return []


def _write_cookies(cookie_list: list[dict]) -> None:
    Path(COOKIES_FILE).parent.mkdir(parents=True, exist_ok=True)
    with os.fdopen(os.open(COOKIES_FILE, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "w", encoding="utf-8") as handle:
        os.fchmod(handle.fileno(), 0o600)
        json.dump(cookie_list, handle, indent=2)


def _has_valid_session() -> bool:
    return _cookies_authenticated(_load_cookies())


def _server_credentials() -> tuple[str, str]:
    return SERVER_PINTEREST_EMAIL, SERVER_PINTEREST_PASSWORD


def _extract_chrome_cookies() -> list[dict]:
    import browser_cookie3  # type: ignore

    raw_cookies = browser_cookie3.chrome(domain_name=".pinterest.com")
    cookie_list: list[dict] = []
    for cookie in raw_cookies:
        entry: dict = {
            "name": cookie.name,
            "value": cookie.value,
            "domain": cookie.domain,
            "path": cookie.path,
            "secure": bool(cookie.secure),
        }
        if cookie.expires:
            entry["expiry"] = cookie.expires
        cookie_list.append(entry)
    return cookie_list


def _collect_browser_cookies(
    email: str,
    password: str,
    wait: int,
    q: queue.Queue[dict] | None = None,
    *,
    headless: bool,
) -> list[dict]:
    def log(text: str) -> None:
        if q is not None:
            _job_log(q, text)

    log("Spoustim Playwright login...")
    _ensure_playwright_browser(q or queue.Queue())
    scraper = PinterestDL.with_browser(
        browser_type="chromium",
        headless=headless,
        incognito=True,
        verbose=False,
        enable_images=True,
    )
    try:
        scraper.login(email, password)
        log(f"Cekam {wait} s na dokonceni autentizace...")
        time.sleep(wait)
        cookies = scraper.browser.context.cookies()  # type: ignore[assignment]
        selenium_cookies: list[dict] = []
        for cookie in cookies:
            entry = {
                "name": cookie.get("name", ""),
                "value": cookie.get("value", ""),
                "domain": cookie.get("domain", ""),
                "path": cookie.get("path", "/"),
                "secure": cookie.get("secure", False),
            }
            if "expires" in cookie and cookie["expires"] > 0:
                entry["expiry"] = int(cookie["expires"])
            selenium_cookies.append(entry)
        return selenium_cookies
    finally:
        try:
            scraper.close()
        except Exception:
            pass


# ── pages ──────────────────────────────────────────────────────────────────

@app.route("/")
def index():
    logged_in = _has_valid_session()
    return render_template(
        "index.html",
        default_output=DEFAULT_OUTPUT,
        logged_in=logged_in,
        cloud_mode=CLOUD_MODE,
        host_label=request.host,
        saved_email=_saved_email(),
        auto_login_available=(_credential_available() or (not CLOUD_MODE and sys.platform == "darwin")),
        single_user_mode=SINGLE_USER_MODE,
        server_account_email=SERVER_PINTEREST_EMAIL,
    )


@app.route("/favicon.ico")
def favicon():
    return send_file(
        Path(app.root_path) / "static" / "favicon.svg",
        mimetype="image/svg+xml",
        download_name="favicon.svg",
    )


# ── login ──────────────────────────────────────────────────────────────────

@app.route("/api/login/status")
def api_login_status():
    return jsonify(
        {
            "logged_in": _has_valid_session(),
            "cookies_file": COOKIES_FILE,
            "cloud_mode": CLOUD_MODE,
            "saved_email": _saved_email(),
            "credential_available": _credential_available(),
            "auto_login_available": (_credential_available() or (not CLOUD_MODE and sys.platform == "darwin")),
            "single_user_mode": SINGLE_USER_MODE,
            "server_account_email": SERVER_PINTEREST_EMAIL,
        }
    )


@app.route("/api/login", methods=["POST"])
def api_login():
    data = request.get_json(force=True)
    email = (data.get("email") or "").strip()
    password = (data.get("password") or "")
    wait = max(10, min(60, int(data.get("wait", 20))))
    remember = bool(data.get("remember", not CLOUD_MODE))

    if SINGLE_USER_MODE and not (email and password):
        email, password = _server_credentials()

    if not email or not password:
        return jsonify({"error": "Email a heslo jsou povinné"}), 400

    job_id = uuid.uuid4().hex
    q: queue.Queue[dict] = queue.Queue()
    _jobs[job_id] = {"queue": q, "status": "running", "proc": None}

    if CLOUD_MODE:
        def worker():
            status = "error"
            try:
                _job_log(q, "Zkousim automaticke prihlaseni pres headless Chromium…")
                selenium_cookies = _collect_browser_cookies(
                    email,
                    password,
                    wait,
                    q,
                    headless=True,
                )
                _write_cookies(selenium_cookies)
                if _cookies_authenticated(selenium_cookies):
                    if remember:
                        _remember_email(email)
                    _job_log(q, "✓ Prihlaseni uspesne, cookies ulozeny.")
                    status = "done"
                else:
                    _job_log(
                        q,
                        "Automaticky login nevratil overene auth cookies. Zkuste upload cookies JSON jako fallback.",
                    )
            except Exception as exc:
                _job_log(q, f"Chyba: {exc}")
            finally:
                _jobs[job_id]["status"] = status
                q.put({"type": "done", "status": status})

        threading.Thread(target=worker, daemon=True).start()
        return jsonify({"job_id": job_id})

    cmd = [
        *shlex.split(PINTEREST_DL_CMD), "login",
        "--headful", "--wait", str(wait),
        "-o", COOKIES_FILE,
    ]

    def worker():
        status = "error"
        try:
            proc = subprocess.Popen(
                cmd,
                stdin=subprocess.PIPE,
                stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                text=True, bufsize=1,
                env={**os.environ, "PYTHONUNBUFFERED": "1"},
            )
            _jobs[job_id]["proc"] = proc
            # feed credentials — getpass() falls back to stdin when no tty
            proc.stdin.write(f"{email}\n{password}\n")
            proc.stdin.flush()
            proc.stdin.close()

            for raw in iter(proc.stdout.readline, ""):
                line = raw.rstrip()
                if line:
                    q.put({"type": "log", "text": line})
            proc.stdout.close()
            rc     = proc.wait()
            status = "done" if rc == 0 else "error"
            if status == "done" and _has_valid_session() and remember:
                _remember_email(email)
                if sys.platform == "darwin":
                    try:
                        _save_password_to_keychain(email, password)
                        q.put({"type": "log", "text": "Prihlaseni ulozeno do tohoto Macu."})
                    except Exception as exc:
                        q.put({"type": "log", "text": f"Poznamka: credential storage selhal: {exc}"})
                else:
                    q.put({"type": "log", "text": "Heslo se na této platformě neukládá."})
        except Exception as exc:
            q.put({"type": "log", "text": f"Chyba: {exc}"})
        _jobs[job_id]["status"] = status
        q.put({"type": "done", "status": status})

    threading.Thread(target=worker, daemon=True).start()
    return jsonify({"job_id": job_id})


@app.route("/api/login/auto", methods=["POST"])
def api_login_auto():
    job_id = uuid.uuid4().hex
    q: queue.Queue[dict] = queue.Queue()
    _jobs[job_id] = {"queue": q, "status": "running", "proc": None}

    def worker():
        status = "error"
        try:
            if _has_valid_session():
                _job_log(q, "Existujici Pinterest session je porad platna.")
                status = "done"
            else:
                try:
                    _job_log(q, "Zkousim obnovit relaci z lokalniho Chrome...")
                    cookie_list = _extract_chrome_cookies()
                    if _cookies_authenticated(cookie_list):
                        _write_cookies(cookie_list)
                        _job_log(q, "✓ Relace obnovena z Chrome cookies.")
                        status = "done"
                except ImportError:
                    _job_log(q, "browser-cookie3 neni nainstalovan; preskakuji Chrome restore.")
                except Exception as exc:
                    _job_log(q, f"Chrome restore selhal: {exc}")

            if status != "done":
                if SINGLE_USER_MODE:
                    email, password = _server_credentials()
                else:
                    email = _saved_email()
                    if sys.platform == "darwin" and not CLOUD_MODE:
                        password = _read_password_from_keychain(email)
                    else:
                        password = ""
                if email and password:
                    _job_log(q, f"Zkousim automaticky login pro {email}...")
                    cookie_list = _collect_browser_cookies(
                        email,
                        password,
                        AUTO_LOGIN_WAIT,
                        q,
                        headless=True,
                    )
                    if _cookies_authenticated(cookie_list):
                        _write_cookies(cookie_list)
                        _job_log(q, "✓ Relace obnovena z ulozenych prihlasovacich udaju.")
                        status = "done"
                    else:
                        _job_log(q, "Ulozene prihlasovaci udaje nevratily platnou session.")

            if status != "done":
                _job_log(q, "Automaticke obnoveni nebylo dostupne.")
        except Exception as exc:
            _job_log(q, f"Chyba: {exc}")
        finally:
            _jobs[job_id]["status"] = status
            q.put({"type": "done", "status": status})

    threading.Thread(target=worker, daemon=True).start()
    return jsonify({"job_id": job_id})


@app.route("/api/login/stream/<job_id>")
def api_login_stream(job_id: str):
    if job_id not in _jobs:
        return jsonify({"error": "unknown job"}), 404

    def generate():
        q = _jobs[job_id]["queue"]
        yield f"data: {json.dumps({'type': 'connected'})}\n\n"
        while True:
            try:
                msg = q.get(timeout=SSE_PING_INTERVAL)
                yield f"data: {json.dumps(msg)}\n\n"
                if msg.get("type") == "done":
                    break
            except queue.Empty:
                yield f"data: {json.dumps({'type': 'ping'})}\n\n"

    return Response(
        generate(),
        mimetype="text/event-stream",
        headers={"Cache-Control": "no-cache", "X-Accel-Buffering": "no"},
    )


@app.route("/api/logout", methods=["POST"])
def api_logout():
    try:
        Path(COOKIES_FILE).unlink(missing_ok=True)
    except Exception:
        pass
    email = _saved_email()
    _forget_email()
    _delete_password_from_keychain(email)
    return jsonify({"ok": True})


@app.route("/api/login/upload", methods=["POST"])
def api_login_upload():
    uploaded = request.files.get("cookies_file")
    if not uploaded:
        return jsonify({"error": "Chybi cookies JSON soubor."}), 400

    try:
        payload = json.load(uploaded.stream)
    except json.JSONDecodeError:
        return jsonify({"error": "Soubor neni validni JSON."}), 400

    if not isinstance(payload, list):
        return jsonify({"error": "Cookies soubor musi obsahovat seznam cookie objektu."}), 400

    _write_cookies(payload)

    return jsonify({"ok": True, "count": len(payload)})


@app.route("/api/login/open-chrome", methods=["POST"])
def api_login_open_chrome():
    """Open Pinterest login page in the system's default browser."""
    if CLOUD_MODE:
        return jsonify({"error": "Tato akce neni v Railway dostupna."}), 400
    webbrowser.open("https://www.pinterest.com/login/")
    return jsonify({"ok": True})


@app.route("/api/login/extract-chrome", methods=["POST"])
def api_login_extract_chrome():
    """Extract Pinterest cookies from Chrome and save to cookies file."""
    if CLOUD_MODE:
        return jsonify({"error": "Extrakce z lokalniho Chrome neni v Railway dostupna."}), 400
    try:
        cookie_list = _extract_chrome_cookies()

        if not cookie_list:
            return jsonify({"error": "Žádné Pinterest cookies nenalezeny v Chrome. Prosím přihlaste se do Pinterest v prohlížeči a zkuste znovu."}), 404

        _write_cookies(cookie_list)

        return jsonify({"ok": True, "count": len(cookie_list)})

    except ImportError:
        return jsonify({"error": "Modul browser-cookie3 není nainstalován."}), 500
    except Exception as exc:
        return jsonify({"error": f"Chyba při extrakci cookies: {exc}"}), 500


# ── preview ────────────────────────────────────────────────────────────────

def _build_artist_queries(name: str, chips: List[str]) -> List[str]:
    """Build many focused, relevance-anchored query variants.

    Every query contains the full artist name, so the strict relevance filter
    can safely keep the results clean. Diverse suffixes (medium / context /
    art-type) maximise recall across Pinterest's index without adding noise.
    """
    base = name.strip()
    chip_str = " ".join(chips).strip() if chips else ""

    queries: List[str] = []
    # primary: name + user chips (most specific)
    if chip_str:
        queries.append(f"{base} {chip_str}")
    # bare name is the highest-recall query (artist's main feed)
    if base not in queries:
        queries.append(base)

    # Méně, ale navzájem odlišných dotazů: singular/plural a synonymní varianty
    # ("painting"/"paintings", "work"/"works") vracejí téměř identické sady —
    # jen prodlužovaly hledání, aniž by přidaly unikátní piny.
    suffixes = [
        "paintings", "artwork", "art",
        "drawings", "prints", "portraits",
        "oil painting",
        "exhibition", "painter",
    ]
    for suffix in suffixes:
        q = f"{base} {suffix}"
        if q not in queries:
            queries.append(q)
    return queries


def _relevance_keywords(name: str) -> Tuple[str, List[str]]:
    """Return (surname_token, [significant_tokens]) for strict matching.

    Surname is the most distinctive token (usually the last long word), e.g.
    'Luc Tuymans' -> ('tuymans', ['tuymans']); 'Vincent van Gogh' -> ('gogh', ...).
    """
    words = re.findall(r"[\w'-]+", name.lower())
    sig = [w for w in words if len(w) >= 4]
    if not sig:
        sig = [w for w in words if w]
    surname = sig[-1] if sig else ""
    return surname, sig


def _media_relevance_text(m: PinterestMedia) -> str:
    parts = [m.alt or "", m.title or "", m.description or "", m.link or "", m.origin or ""]
    return " ".join(parts).lower()


# ============================================================================
# Quality filtering — domain intelligence + AI/fan-art detection + scoring
# ============================================================================
# Řeší 4 typy bulshitu: stejné jméno jiný člověk, fan art/kopie, nesouvisející
# piny, AI imitace. Nahrazuje naivní substring matching scoring systémem.

# Profesionální / muzejní zdroje — strong signal, že jde o originál daného umělce.
TRUSTED_ART_DOMAINS = frozenset({
    "wikiart.org", "wikipedia.org", "wikimedia.org", "commons.wikimedia.org",
    "artsy.net", "artnet.com", "mutualart.com",
    "moma.org", "tate.org.uk", "metmuseum.org", "nga.gov",
    "louvre.fr", "rijksmuseum.nl", "museodelprado.es", "prado.es",
    "guggenheim.org", "guggenheim-bilbao.es",
    "christies.com", "sothebys.com", "bonhams.com", "phillips.com",
    "google.com", "artsandculture.google.com", "googleartproject.com",
    "smk.dk", "artic.edu", "barnesfoundation.org",
    "phillips-collection.org", "nationalgallery.org.uk", "nationalgallery.ie",
    "musee-orsay.fr", "musee-picasso.fr", "museematissedelnice.fr",
    "van-gogh.org", "vangoghmuseum.nl",
    "mucha.cz", "mucha.org", "mucha.foundation",
    "khanacademy.org", "smarthistory.org",
    "theartstory.org", "artble.com", "artcyclopedia.com",
    "meisterdrucke.cz", "meisterdrucke.com",
    "posterazzi.com", "bridgemanimages.com",
})

# Spam / marketplace / sociální sítě — slabý signal, často reposty/fan art.
SPAM_DOMAINS = frozenset({
    "tumblr.com", "blogspot.com", "wordpress.com",
    "deviantart.com", "deviantart.net",
    "etsy.com", "redbubble.com", "teepublic.com", "society6.com",
    "fineartamerica.com", "saatchiart.com", "pixels.com",
    "pinterest.ca", "pinterest.co.uk", "pinterest.fr", "pinterest.de",
    "pinterest.es", "pinterest.it", "pinterest.com.au", "pinterest.jp",
    "facebook.com", "instagram.com", "twitter.com", "x.com",
    "amazon.com", "amazon.co.uk", "ebay.com", "aliexpress.com",
    "i.pinimg.com",  # Pinterest CDN — nutno brát s rezervou
})

# AI / fan-art indikátory — match v description/title znamená penalizaci.
AI_FANART_PATTERNS = [
    re.compile(p, re.IGNORECASE)
    for p in (
        r"\bai[\s\-]?generated\b", r"\bmidjourney\b", r"\bstable[\s\-]?diffusion\b",
        r"\bdall[\s\-]?e\b", r"\bchatgpt\b", r"\bgenerated\s+by\s+ai\b",
        r"\bin\s+the\s+style\s+of\b", r"\binspired\s+by\b",
        r"\bfan\s*art\b", r"\bcopy\s+of\b", r"\breproduction\b",
        r"\bmy\s+painting\b", r"\bmy\s+take\s+on\b", r"\bmy\s+interpretation\b",
        r"\bafter\s+\w+\s+(painting|artwork|masterpiece)\b",
        r"\bdigital\s+art\b", r"\bnft\b", r"\bconcept\s+art\b",
    )
]


def _strip_accents(text: str) -> str:
    """Normalize diakritiku — 'Müller' → 'Muller', 'Munch' == 'Münch'."""
    import unicodedata
    nfkd = unicodedata.normalize("NFKD", text)
    return "".join(c for c in nfkd if not unicodedata.combining(c))


def _name_word_boundary_match(name: str, text: str) -> bool:
    """Match jména jako celé slovo/fráze (word boundaries), ne substring.

    Řeší leak jako 'gogh' matching 'vangoghland' nebo 'picasso' matching
    'picasso-fan-art.tumblr'. Case-insensitive + diakritika-normalizované.
    """
    norm_name = _strip_accents(name.lower()).strip()
    norm_text = _strip_accents(text.lower())
    # Víceslovné jméno: chceme frázi. Word boundary funguje pro ASCII slova.
    pattern = r"\b" + re.escape(norm_name) + r"\b"
    return re.search(pattern, norm_text) is not None


def _detect_ai_fanart(m: PinterestMedia) -> bool:
    """Vrací True pokud pin obsahuje AI/fan-art indikátor v textu."""
    text = _media_relevance_text(m)
    norm = _strip_accents(text)
    return any(p.search(norm) for p in AI_FANART_PATTERNS)


def _score_pin(
    m: PinterestMedia,
    name: str,
    surname: str,
    sig_tokens: List[str],
    *,
    hard_filter: bool = True,
    exclude_ai: bool = True,
) -> Tuple[int, List[str]]:
    """Skóruje pin podle relevance a kvality. Vrací (score, reasons).

    Signály:
      +10 plné jméno v title/alt (word boundary)
      +5  plné jméno v description
      +3  plné jméno v link/domain
      +10 domain v TRUSTED_ART_DOMAINS
      -5  domain v SPAM_DOMAINS
      -8  AI/fan-art pattern
      -3  jen příjmení (ne plné jméno)
      +2  velké rozlišení (>2000px)
      -10 žádný name match (exclude)
    """
    reasons: List[str] = []
    score = 0

    norm_name = _strip_accents(name.lower()).strip()
    norm_surname = _strip_accents(surname.lower())
    title_alt = _strip_accents(" ".join([m.title or "", m.alt or ""]).lower())
    desc = _strip_accents(m.description or "").lower()
    link_dom = _strip_accents(" ".join([m.link or "", m.domain or ""]).lower())

    # L1: plné jméno matching (word boundary)
    full_in_title = bool(norm_name) and _name_word_boundary_match(norm_name, title_alt)
    full_in_desc = bool(norm_name) and _name_word_boundary_match(norm_name, desc)
    full_in_link = bool(norm_name) and _name_word_boundary_match(norm_name, link_dom)
    any_full_match = full_in_title or full_in_desc or full_in_link

    # Surname-only fallback (používá se jen pro scoring, ne pro exclude)
    surname_in_text = bool(norm_surname) and _name_word_boundary_match(norm_surname, _media_relevance_text(m))

    if not any_full_match and not surname_in_text:
        # Žádný relevantní match — exclude úplně.
        score -= 10
        reasons.append("žádné jméno v textu")
        return (score, reasons)

    if full_in_title:
        score += 10
        reasons.append("jméno v title/alt")
    if full_in_desc:
        score += 5
        reasons.append("jméno v description")
    if full_in_link:
        score += 3
        reasons.append("jméno v link/domain")

    if not any_full_match and surname_in_text:
        score -= 3
        reasons.append("jen příjmení (ne plné)")

    # L2: domain intelligence
    domain = (m.domain or "").lower()
    if domain:
        if domain in TRUSTED_ART_DOMAINS:
            score += 10
            reasons.append(f"trusted source ({domain})")
        elif domain in SPAM_DOMAINS:
            score -= 5
            reasons.append(f"spam source ({domain})")
        elif "pinterest" in domain:
            # Pinterest sám — neutrální (většina pinů)
            pass

    # L3: AI / fan-art detection
    if _detect_ai_fanart(m):
        reasons.append("AI/fan-art pattern")
        if exclude_ai:
            # Hard exclude — pin se zahodí úplně
            score -= 100
        else:
            # Jen penalizace, ale pin může projít pokud má jiné silné signály
            score -= 8

    # L4: rozlišení bonus
    if m.resolution and m.resolution[0] >= 2000 and m.resolution[1] >= 2000:
        score += 2
        reasons.append("vysoké rozlišení")

    if hard_filter and score < 0:
        # Tvrdý filtr: zahodit pin se záporným skóre
        score -= 50

    return (score, reasons)


def _relevance_filter(
    medias: List[PinterestMedia],
    name: str,
    *,
    strictness: int = 65,
    exclude_ai: bool = True,
    query_hits: Optional[dict] = None,
    base_bonus: int = 0,
    base_reason: str = "",
    log=None,
) -> List[PinterestMedia]:
    """Scoring-based relevance + quality filter.

    Nahrazuje původní substring-only filtr. Vyhodnocuje jméno (word boundary),
    zdrojovou doménu (trusted/spam) a AI/fan-art indikátory. Vrací piny seřazené
    podle kvality sestupně. Přísnost 0 důvěřuje rankingům zdrojů; 100 vyžaduje
    silnou textovou či zdrojovou stopu. Vyloučení AI/fan-art zůstává nezávislé.
    """
    def announce(msg: str) -> None:
        if log:
            log(msg)
        else:
            _job_log_global(msg)

    surname, sig = _relevance_keywords(name)
    if not surname:
        return medias

    before = len(medias)
    scored: List[Tuple[int, PinterestMedia, List[str]]] = []
    for m in medias:
        score, reasons = _score_pin(
            m, name, surname, sig,
            # Prahování se provádí níže, aby nízká přísnost skutečně mohla
            # pustit Pinterestem relevantně seřazené piny bez metadat.
            hard_filter=False, exclude_ai=exclude_ai,
        )
        # Nezávislé dotazy jsou nezávislá potvrzení: doporučovací šum se mezi
        # dotazy nemíchá stabilně, skutečná díla ano. Bonus zvedne piny bez
        # jména v textu (-10) nad výchozí práh, pokud je našly >= 2 dotazy.
        hits = (query_hits or {}).get(m.src, 1)
        if hits >= 2:
            score += 10 if hits < 5 else 13
            reasons.append(f"nalezen {hits} dotazy")
        if base_bonus:
            score += base_bonus
            if base_reason:
                reasons.append(base_reason)
        # Bonusy nesmí obejít AI/fan-art vyloučení (early-return v _score_pin
        # přeskakuje AI kontrolu u pinů bez jména v textu).
        if exclude_ai and score >= 0 and _detect_ai_fanart(m):
            score = -100
            reasons.append("AI/fan-art pattern")
        scored.append((score, m, reasons))

    strictness = max(0, min(100, strictness))
    # -20 na levém konci propustí i Pinterestem nalezené piny bez textové
    # shody (-10); +10 na pravém konci vyžaduje prakticky plnou shodu jména.
    threshold = -20 + (strictness * 0.30)
    kept = [(s, m, r) for (s, m, r) in scored if s >= threshold]
    excluded = [(s, m, r) for (s, m, r) in scored if s < threshold]

    # Seřadit sestupně podle skóre
    kept.sort(key=lambda t: t[0], reverse=True)
    result = [m for (_, m, _) in kept]

    announce(
        f"Kontrola relevance ({strictness} %, práh {threshold:+.1f}): "
        f"{before} → {len(result)} (zahozeno {len(excluded)}). "
        f"Top score: {kept[0][0] if kept else '—'} ({', '.join(kept[0][2]) if kept else ''})"
    )
    return result


def _megapixel_filter(medias: List[PinterestMedia], min_mp: float) -> List[PinterestMedia]:
    if not min_mp or min_mp <= 0:
        return medias
    threshold = min_mp * 1_000_000
    kept = [m for m in medias if m.resolution and m.resolution[0] and m.resolution[1]
            and m.resolution[0] * m.resolution[1] >= threshold]
    return kept


def _split_csv(value) -> List[str]:
    return [w.strip().lower() for w in str(value or "").replace(";", ",").split(",") if w.strip()]


def _keyword_filter(
    medias: List[PinterestMedia],
    must_contain: List[str],
    exclude: List[str],
    log=None,
) -> List[PinterestMedia]:
    """Keep results matching user keyword constraints.

    - must_contain: keep only if at least one of these words appears (OR).
    - exclude: drop if any of these words appears.
    Both match as substrings across alt/title/description/link/origin.
    Handy for disambiguating artists with common or shared names (e.g. exclude
    'schloss, castle, neuschwanstein' to separate painter Julius Hofmann from
    the 19th-c. architect of the same name).
    """
    must = [w for w in (must_contain or []) if w]
    excl = [w for w in (exclude or []) if w]
    if not must and not excl:
        return medias
    before = len(medias)
    kept: List[PinterestMedia] = []
    for m in medias:
        text = _media_relevance_text(m)
        if must and not any(w in text for w in must):
            continue
        if excl and any(w in text for w in excl):
            continue
        kept.append(m)
    if len(kept) != before:
        msg = f"Klíčový filtr (musí obsahovat {must!r}, vyloučit {excl!r}): {before} → {len(kept)}."
        if log:
            log(msg)
        else:
            _job_log_global(msg)
    return kept


def _job_log_global(text: str) -> None:
    """Best-effort log line when no job queue is available."""
    try:
        logger = __import__("logging").getLogger(__name__)
        logger.info(text)
    except Exception:
        pass


def _phash_thumb_url(src: str) -> str:
    """Pinterest CDN umí malé varianty — pro pHash stačí 236px náhled.

    Stahovat originály kvůli 32×32 hashi je řádově pomalejší; u ne-Pinterest
    zdrojů vracíme původní URL.
    """
    if "pinimg.com" in src:
        return re.sub(r"/(originals|\d+x)/", "/236x/", src, count=1)
    return src


def _phash_dedup(
    medias: List[PinterestMedia],
    threshold: int = 6,
    workers: int = 32,
    timeout: float = 5.0,
    log=None,
    cancelled=lambda: False,
) -> List[PinterestMedia]:
    """Remove near-duplicate images by perceptual hash.

    Downloads a small version of each image, computes pHash, and keeps only the
    first of each cluster whose Hamming distance <= ``threshold``.
    """
    try:
        import imagehash
        from PIL import Image
    except ImportError:
        if log:
            log("imagehash/Pillow nedostupné — přeskakuji deduplikaci.")
        return medias
    import io
    from concurrent.futures import ThreadPoolExecutor, as_completed

    hashes: Dict[int, Any] = {}

    def compute(m: PinterestMedia):
        if cancelled():
            return m, None
        try:
            url = m.thumbnail or _phash_thumb_url(m.src)
            r = requests.get(url, timeout=timeout, stream=True)
            if r.status_code != 200 and url != m.src:
                r = requests.get(m.src, timeout=timeout, stream=True)
            r.raw.decode_content = True
            data = r.content
            with Image.open(io.BytesIO(data)) as im:
                im.load()
                small = im.convert("RGB").resize((32, 32))
            return m, imagehash.phash(small, hash_size=8)
        except Exception:
            return m, None

    with ThreadPoolExecutor(max_workers=workers) as pool:
        futures = [pool.submit(compute, m) for m in medias]
        for fut in as_completed(futures):
            m, h = fut.result()
            if h is not None:
                hashes[id(m)] = h

    kept: List[PinterestMedia] = []
    kept_hashes: List[Any] = []
    dropped = 0
    for m in medias:
        h = hashes.get(id(m))
        if h is None:
            kept.append(m)  # keep items we couldn't hash
            continue
        if any(abs(h - kh) <= threshold for kh in kept_hashes):
            dropped += 1
            continue
        kept.append(m)
        kept_hashes.append(h)
    if dropped and log:
        log(f"pHash dedup: odstraněno {dropped} duplikátů/repostů (zůstalo {len(kept)}).")
    return kept


def _resolution_filter(medias: List[PinterestMedia], min_res: Tuple[int, int]) -> List[PinterestMedia]:
    mw, mh = min_res
    if not mw and not mh:
        return medias
    kept: List[PinterestMedia] = []
    for m in medias:
        w, h = m.resolution or (0, 0)
        if (not mw or w >= mw) and (not mh or h >= mh):
            kept.append(m)
    return kept


@app.route("/api/preview", methods=["POST"])
def api_preview():
    data    = request.get_json(force=True)
    count   = max(1, int(data.get("count", 500)))
    mode    = data.get("mode", "search")   # "search" | "scrape" | "artist"
    min_res = (int(data.get("min_w", 0) or 0), int(data.get("min_h", 0) or 0))
    min_mp  = float(data.get("min_mp", 0) or 0)
    sources = data.get("sources") or ["pinterest"]
    dedup   = bool(data.get("dedup", True))
    kw_must = _split_csv(data.get("kw_include"))
    kw_excl = _split_csv(data.get("kw_exclude"))
    # 0 = důvěra v ranking zdroje, 100 = jen silně doložené shody v metadatech.
    relevance_strictness = max(0, min(100, int(data.get("relevance_strictness", 65))))
    # AI/fan-art exclude — defaultně zapnutý (zahodí piny s AI_FANART_PATTERNS)
    exclude_ai = bool(data.get("exclude_ai", True))

    job_id = uuid.uuid4().hex
    q: queue.Queue[dict] = queue.Queue()
    _jobs[job_id] = {"queue": q, "status": "running"}

    def log(text: str) -> None:
        if _jobs[job_id]["status"] != "stopped":
            _job_log(q, text)

    def finalize(medias: List[PinterestMedia]) -> None:
        if _jobs[job_id]["status"] == "stopped":
            return
        medias = _keyword_filter(medias, kw_must, kw_excl, log=log)
        before = len(medias)
        medias = _resolution_filter(medias, min_res)
        if len(medias) != before:
            log(f"Velikostní filtr (>= {min_res[0]}×{min_res[1]}px): {before} → {len(medias)}")
        before = len(medias)
        medias = _megapixel_filter(medias, min_mp)
        if min_mp and len(medias) != before:
            log(f"Megapixel filtr (>= {min_mp}MP): {before} → {len(medias)}")
        # dedup by src URL
        seen: set = set()
        uniq: List[PinterestMedia] = []
        for m in medias:
            if m.src not in seen:
                seen.add(m.src)
                if not m.source:
                    m.source = "pinterest"
                uniq.append(m)
        medias = uniq
        if dedup:
            log("Odstraňuji vizuální duplicity z náhledů…")
            medias = _phash_dedup(medias, workers=8, log=log,
                                  cancelled=lambda: _jobs[job_id]["status"] == "stopped")
        if _jobs[job_id]["status"] == "stopped":
            return
        # ``count`` is a user-facing maximum, not a per-query target. Artist
        # mode deliberately oversamples before filtering, but must never send
        # thousands of items back when the user requested a small result set.
        if len(medias) > count:
            log(f"Limit výsledků: {len(medias)} → {count}")
            medias = medias[:count]
        media_dicts = [m.to_dict() for m in medias]
        _preview_cache[job_id] = media_dicts
        _jobs[job_id]["status"] = "done"
        q.put({"type": "preview_done", "count": len(media_dicts)})

    # artist mode — multi-query
    if mode == "artist":
        name  = (data.get("name") or "").strip()
        chips = [c.strip() for c in data.get("chips", []) if c.strip()]
        if not name:
            return jsonify({"error": "Jméno umělce je povinné"}), 400
        queries = _build_artist_queries(name, chips)

        def worker():
            try:
                logged_in = Path(COOKIES_FILE).exists()
                if logged_in:
                    log("🔓 Přihlášen — používám cookies")
                else:
                    log("🔒 Nepřihlášen — omezené výsledky")

                pinterest_medias: List[PinterestMedia] = []

                if "pinterest" in sources:
                    log(f"Pinterest: spouštím {len(queries)} dotazů souběžně…")
                    # ``count`` applies to the combined result, not to every
                    # generated query. Oversample 2x to leave room for quality
                    # filtering. 150/query keeps a 2,000-item request feasible
                    # (instead of silently capping its raw candidate pool at 1,650).
                    per_query = min(150, max(20, (count * 2 + len(queries) - 1) // len(queries)))
                    results_lock = threading.Lock()
                    all_medias: List[PinterestMedia] = []
                    # src -> počet dotazů, které pin vrátily (nezávislá potvrzení relevance)
                    query_hits: dict = {}
                    n_total = len(queries)
                    n_done = [0]

                    def run_query(qtext: str):
                        if _jobs[job_id]["status"] == "stopped":
                            return
                        try:
                            scraper = PinterestDL.with_api(max_retries=2)
                            scraper.cancelled = lambda: _jobs[job_id]["status"] == "stopped"
                            if logged_in:
                                scraper.with_cookies_path(COOKIES_FILE)
                            found = scraper.search(qtext, per_query, min_resolution=min_res, bookmarksCount=2)
                            batch_dicts = [m.to_dict() for m in found]
                            with results_lock:
                                seen_in_query: set = set()
                                for m in found:
                                    if m.src not in seen_in_query:
                                        seen_in_query.add(m.src)
                                        query_hits[m.src] = query_hits.get(m.src, 0) + 1
                                all_medias.extend(found)
                                n_done[0] += 1
                                pct = round(n_done[0] / n_total * 100)
                                q.put({"type": "batch",
                                       "images": batch_dicts,
                                       "pct": pct,
                                       "found": len(all_medias),
                                       "done": n_done[0],
                                       "total": n_total})
                            log(f'  ✓ Pinterest "{qtext}" → {len(found)} výsledků')
                        except Exception as exc:
                            with results_lock:
                                n_done[0] += 1
                                pct = round(n_done[0] / n_total * 100)
                                q.put({"type": "progress",
                                       "pct": pct,
                                       "found": len(all_medias),
                                       "done": n_done[0],
                                       "total": n_total})
                            log(f'  ✗ Pinterest "{qtext}" → chyba: {exc}')

                    from concurrent.futures import ThreadPoolExecutor
                    # Jedna vlna: každý dotaz má vlastní vlákno, doba = nejpomalejší dotaz.
                    with ThreadPoolExecutor(max_workers=max(1, len(queries))) as pool:
                        list(pool.map(run_query, queries))

                    # dedup by URL + strict relevance filter
                    seen_src: set = set()
                    for m in all_medias:
                        if m.src not in seen_src:
                            seen_src.add(m.src)
                            pinterest_medias.append(m)
                    log(f"Pinterest: unikátních před filtrem: {len(pinterest_medias)}")
                    pinterest_medias = _relevance_filter(
                        pinterest_medias, name,
                        strictness=relevance_strictness, exclude_ai=exclude_ai,
                        query_hits=query_hits, log=log,
                    )

                    # Expanze přes související piny: search index vrací ~100
                    # pinů na dotaz, ale skutečná hloubka Pinterestu je v
                    # related pins ověřených nálezů. Rozšiřujeme, dokud je
                    # poptávka po dalších výsledcích.
                    if _jobs[job_id]["status"] == "stopped":
                        return
                    if len(pinterest_medias) < count and pinterest_medias:
                        seeds = [m for m in pinterest_medias if m.id][:16]
                        log(f"Expanze: související piny pro {len(seeds)} nejlepších nálezů…")
                        related_all: List[PinterestMedia] = []
                        rel_lock = threading.Lock()

                        # Jedna sada anonymních cookies pro všechny seedy — bez
                        # sdílení si každý Api instance stahuje homepage znovu.
                        try:
                            shared_cookies = requests.get(
                                "https://www.pinterest.com", timeout=10
                            ).cookies.get_dict()
                        except Exception:
                            shared_cookies = None

                        def run_related(seed: PinterestMedia):
                            if _jobs[job_id]["status"] == "stopped":
                                return
                            try:
                                scraper = PinterestDL.with_api(max_retries=1)
                                scraper.cancelled = lambda: _jobs[job_id]["status"] == "stopped"
                                if shared_cookies:
                                    scraper.cookies = shared_cookies
                                rel = scraper.scrape(
                                    f"https://www.pinterest.com/pin/{seed.id}/",
                                    30, min_resolution=min_res, delay=0,
                                )
                                with rel_lock:
                                    related_all.extend(rel)
                            except Exception:
                                pass

                        # Timebox: expanze je bonus, nesmí násobit dobu hledání.
                        # shutdown(wait=False) — nečekáme na dobíhající sítě,
                        # opozdilci jen tiše dopíší do related_all (ignorováno).
                        from concurrent.futures import wait as futures_wait
                        pool = ThreadPoolExecutor(max_workers=len(seeds) or 1)
                        futures = [pool.submit(run_related, s) for s in seeds]
                        done_f, pending_f = futures_wait(futures, timeout=25)
                        pool.shutdown(wait=False, cancel_futures=True)
                        if pending_f:
                            log(f"Expanze: timebox 25 s — {len(pending_f)} seedů přeskočeno")
                        with rel_lock:
                            related_all = list(related_all)

                        fresh = [m for m in related_all if m.src not in seen_src]
                        for m in fresh:
                            seen_src.add(m.src)
                        log(f"Expanze: {len(related_all)} souvisejících, {len(fresh)} nových kandidátů")
                        if fresh:
                            # Související pin ověřeného díla nese vlastní důkaz
                            # relevance — bonus nahrazuje chybějící jméno v textu.
                            related_kept = _relevance_filter(
                                fresh, name,
                                strictness=relevance_strictness, exclude_ai=exclude_ai,
                                base_bonus=10, base_reason="související s ověřeným pinem",
                                log=log,
                            )
                            pinterest_medias.extend(related_kept[: max(0, count - len(pinterest_medias))])
                else:
                    log("Pinterest zdroj je vypnutý.")

                if _jobs[job_id]["status"] == "stopped":
                    return
                google_medias: List[PinterestMedia] = []
                if "google" in sources:
                    try:
                        from pinterest_dl.scrapers import google_scraper
                        gq = name + ((" " + " ".join(chips)) if chips else "")
                        log(f"Web/Google: hledám „{gq}“…")
                        g, engine = google_scraper.search_web_images(gq, count, min_res, min_mp)
                        log(f"Web/Google: {engine} → {len(g)} výsledků")
                        google_medias = _relevance_filter(
                        g, name,
                        strictness=relevance_strictness, exclude_ai=exclude_ai, log=log,
                    )
                    except Exception as exc:
                        log(f"Web/Google chyba: {exc}")

                combined = pinterest_medias + google_medias
                log(f"Celkem před deduplikací/filtrem velikosti: {len(combined)}")
                finalize(combined)

            except Exception as exc:
                if _jobs[job_id]["status"] == "stopped":
                    return
                _jobs[job_id]["status"] = "error"
                log(f"Chyba: {exc}")
                q.put({"type": "done", "status": "error"})

        threading.Thread(target=worker, daemon=True).start()
        return jsonify({"job_id": job_id})

    # single search / scrape
    query = (data.get("query") or "").strip()
    if not query:
        return jsonify({"error": "Query required"}), 400

    def worker():
        try:
            medias: List[PinterestMedia] = []
            if "pinterest" in sources:
                scraper = PinterestDL.with_api()
                scraper.cancelled = lambda: _jobs[job_id]["status"] == "stopped"
                if Path(COOKIES_FILE).exists():
                    scraper.with_cookies_path(COOKIES_FILE)
                    log("🔓 Přihlášen — používám cookies")
                else:
                    log("🔒 Nepřihlášen — omezené výsledky")
                log(f"{'Hledám' if mode == 'search' else 'Scraping'}: {query!r}")
                if mode == "search":
                    medias = scraper.search(query, count, min_resolution=min_res, bookmarksCount=3)
                else:
                    url = query if query.endswith("/") else query + "/"
                    medias = scraper.scrape(url, count, min_resolution=min_res)
                log(f"Pinterest: nalezeno {len(medias)} výsledků.")
            else:
                log("Pinterest zdroj je vypnutý.")

            if _jobs[job_id]["status"] == "stopped":
                return
            if "google" in sources:
                try:
                    from pinterest_dl.scrapers import google_scraper
                    log(f"Web/Google: hledám „{query}“…")
                    g, engine = google_scraper.search_web_images(query, count, min_res, min_mp)
                    log(f"Web/Google: {engine} → {len(g)} výsledků")
                    medias = medias + g
                except Exception as exc:
                    log(f"Web/Google chyba: {exc}")

            finalize(medias)

        except Exception as exc:
            if _jobs[job_id]["status"] == "stopped":
                return
            _jobs[job_id]["status"] = "error"
            log(f"Chyba: {exc}")
            q.put({"type": "done", "status": "error"})

    threading.Thread(target=worker, daemon=True).start()
    return jsonify({"job_id": job_id})


@app.route("/api/preview/result/<job_id>")
def api_preview_result(job_id: str):
    if job_id not in _preview_cache:
        status = _jobs.get(job_id, {}).get("status")
        if status in {"stopped", "error"}:
            return jsonify({"error": "Hledání zastaveno" if status == "stopped" else "Hledání selhalo"}), 409
        return jsonify({"error": "not found"}), 404
    return jsonify({"images": _preview_cache[job_id], "count": len(_preview_cache[job_id])})


@app.route("/api/preview/stream/<job_id>")
def api_preview_stream(job_id: str):
    if job_id not in _jobs:
        return jsonify({"error": "unknown job"}), 404

    def generate():
        q = _jobs[job_id]["queue"]
        yield f"data: {json.dumps({'type': 'connected'})}\n\n"
        while True:
            try:
                msg = q.get(timeout=SSE_PING_INTERVAL)
                yield f"data: {json.dumps(msg)}\n\n"
                if msg.get("type") in ("preview_done", "done"):
                    break
            except queue.Empty:
                yield f"data: {json.dumps({'type': 'ping'})}\n\n"

    return Response(
        generate(),
        mimetype="text/event-stream",
        headers={"Cache-Control": "no-cache", "X-Accel-Buffering": "no"},
    )


# ── download ───────────────────────────────────────────────────────────────

@app.route("/api/download", methods=["POST"])
def api_download():
    data = request.get_json(force=True)
    preview_job_id = data.get("preview_job_id", "")
    selected_ids   = {str(i) for i in data.get("selected_ids", [])}
    output_dir     = (data.get("output") or DEFAULT_OUTPUT).strip()

    if preview_job_id not in _preview_cache:
        return jsonify({"error": "Session vypršela — spusťte nové hledání."}), 404

    all_media = _preview_cache[preview_job_id]
    selected  = (
        [m for m in all_media if str(m["id"]) in selected_ids]
        if selected_ids else all_media
    )
    if not selected:
        return jsonify({"error": "Žádné obrázky nevybrány."}), 400

    # write filtered cache for the CLI download command
    cache_file = f"/tmp/pdl_dl_{preview_job_id}.json"
    with open(cache_file, "w") as f:
        json.dump(selected, f)

    Path(output_dir).mkdir(parents=True, exist_ok=True)

    job_id = uuid.uuid4().hex
    q: queue.Queue[dict] = queue.Queue()
    _jobs[job_id] = {"queue": q, "status": "running", "proc": None}

    cmd = [*shlex.split(PINTEREST_DL_CMD), "download", cache_file, "-o", output_dir]

    def worker():
        status = "error"
        try:
            proc = subprocess.Popen(
                cmd,
                stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                text=True, bufsize=1,
                env={**os.environ, "PYTHONUNBUFFERED": "1"},
            )
            _jobs[job_id]["proc"] = proc
            for raw in iter(proc.stdout.readline, ""):
                line = raw.rstrip()
                if line:
                    q.put({"type": "log", "text": line})
            proc.stdout.close()
            rc     = proc.wait()
            status = "done" if rc == 0 else "error"
        except Exception as exc:
            q.put({"type": "log", "text": f"Fatal: {exc}"})
        _jobs[job_id]["status"] = status
        q.put({"type": "done", "status": status})

    threading.Thread(target=worker, daemon=True).start()
    return jsonify({"job_id": job_id, "count": len(selected)})


@app.route("/api/download-file", methods=["POST"])
def api_download_file():
    data = request.get_json(force=True)
    preview_job_id = data.get("preview_job_id", "")
    selected_ids = {str(i) for i in data.get("selected_ids", [])}

    if preview_job_id not in _preview_cache:
        return jsonify({"error": "Session vyprsela - spuste nove hledani."}), 404

    all_media = _preview_cache[preview_job_id]
    selected = [m for m in all_media if str(m["id"]) in selected_ids] if selected_ids else all_media
    if not selected:
        return jsonify({"error": "Zadne obrazky nevybrany."}), 400

    media = [PinterestMedia.from_dict(item) for item in selected]

    with TemporaryDirectory(prefix="pdl_zip_") as tmpdir:
        temp_root = Path(tmpdir)
        download_dir = temp_root / "files"
        archive_path = temp_root / "pinterest-dl-selection.zip"

        operations.download_media(media, download_dir, download_streams=False)

        with ZipFile(archive_path, "w", compression=ZIP_DEFLATED) as archive:
            for item in media:
                if item.local_path and item.local_path.exists():
                    archive.write(item.local_path, arcname=item.local_path.name)

        return send_file(
            archive_path,
            mimetype="application/zip",
            as_attachment=True,
            download_name="pinterest-dl-selection.zip",
        )


@app.route("/api/download/stream/<job_id>")
def api_download_stream(job_id: str):
    if job_id not in _jobs:
        return jsonify({"error": "unknown job"}), 404

    def generate():
        q = _jobs[job_id]["queue"]
        yield f"data: {json.dumps({'type': 'connected'})}\n\n"
        while True:
            try:
                msg = q.get(timeout=SSE_PING_INTERVAL)
                yield f"data: {json.dumps(msg)}\n\n"
                if msg.get("type") == "done":
                    break
            except queue.Empty:
                yield f"data: {json.dumps({'type': 'ping'})}\n\n"

    return Response(
        generate(),
        mimetype="text/event-stream",
        headers={"Cache-Control": "no-cache", "X-Accel-Buffering": "no"},
    )


@app.route("/api/stop/<job_id>", methods=["POST"])
def api_stop(job_id: str):
    job = _jobs.get(job_id)
    if job:
        proc = job.get("proc")
        if proc and proc.poll() is None:
            proc.terminate()
        job["status"] = "stopped"
        job["queue"].put({"type": "done", "status": "stopped"})
    return jsonify({"ok": True})


if __name__ == "__main__":
    host = "127.0.0.1"
    port = int(os.getenv("PORT", "5050"))
    print(f"\n  Pinterest DL GUI  ->  http://{host}:{port}\n")
    app.run(host=host, port=port, debug=False, threaded=True)
