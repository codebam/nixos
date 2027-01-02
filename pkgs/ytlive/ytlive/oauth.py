"""OAuth 2.0 (installed-app loopback flow) for YouTube Data API sends.

The API key reads public live chat; sending needs an OAuth token with the
youtube.force-ssl scope. The token is obtained once with 'ytlive --login' and
stored in ~/.config/ytlive/token.json (mode 0600).
"""
from __future__ import annotations

import base64
import hashlib
import http.server
import json
import os
import secrets
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
import webbrowser
from pathlib import Path

YOUTUBE_SCOPE = "https://www.googleapis.com/auth/youtube.force-ssl"
AUTH_ENDPOINT = "https://accounts.google.com/o/oauth2/v2/auth"
TOKEN_ENDPOINT = "https://oauth2.googleapis.com/token"


class OAuthError(RuntimeError):
    pass


def config_dir() -> Path:
    base = os.environ.get("XDG_CONFIG_HOME") or os.path.expanduser("~/.config")
    return Path(base) / "ytlive"


def config_path() -> Path:
    return config_dir() / "config.json"


def token_path() -> Path:
    override = os.environ.get("YTLIVE_TOKEN_FILE")
    if override:
        return Path(os.path.expanduser(override))
    return config_dir() / "token.json"


def _read_json(path: Path) -> dict:
    try:
        with open(path, "r", encoding="utf-8") as fh:
            data = json.load(fh)
        return data if isinstance(data, dict) else {}
    except (OSError, json.JSONDecodeError):
        return {}


def _write_json(path: Path, data: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(path.name + ".tmp")
    fd = os.open(str(tmp), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            json.dump(data, fh, indent=2)
            fh.write(chr(10))
    finally:
        os.chmod(tmp, 0o600)
    os.replace(tmp, path)


def load_config(path: Path | None = None) -> dict:
    return _read_json(path or config_path())


def save_config(data: dict, path: Path | None = None) -> None:
    _write_json(path or config_path(), data)


def parse_client_secret(data: dict) -> tuple[str, str]:
    """Accept a downloaded client_secret JSON or a flat client_id/client_secret dict."""
    if isinstance(data.get("installed"), dict):
        data = data["installed"]
    elif isinstance(data.get("web"), dict):
        data = data["web"]
    cid = str(data.get("client_id") or "")
    secret = str(data.get("client_secret") or "")
    if not cid:
        raise OAuthError("OAuth client JSON is missing client_id.")
    return cid, secret


def load_oauth_client(config: dict | None = None, client_file: str | None = None) -> tuple[str, str] | None:
    """Return (client_id, client_secret) from CLI file, env, or config.json."""
    if client_file:
        path = Path(os.path.expanduser(client_file))
        try:
            with open(path, "r", encoding="utf-8") as fh:
                return parse_client_secret(json.load(fh))
        except (OSError, json.JSONDecodeError) as e:
            raise OAuthError("Could not read OAuth client file: " + str(e))
    env_cid = os.environ.get("YTLIVE_CLIENT_ID")
    env_secret = os.environ.get("YTLIVE_CLIENT_SECRET", "")
    if env_cid:
        return env_cid, env_secret
    cfg = config if config is not None else load_config()
    client = cfg.get("oauth_client")
    if isinstance(client, dict):
        cid = str(client.get("client_id") or "")
        if cid:
            return cid, str(client.get("client_secret") or "")
    client_file_cfg = cfg.get("oauth_client_file")
    if client_file_cfg and os.path.isfile(os.path.expanduser(str(client_file_cfg))):
        with open(os.path.expanduser(str(client_file_cfg)), "r", encoding="utf-8") as fh:
            return parse_client_secret(json.load(fh))
    return None


def resolve_api_key(cli_key: str | None = None, config: dict | None = None) -> str:
    if cli_key:
        return cli_key
    for env in ("YTLIVE_API_KEY", "YOUTUBE_API_KEY"):
        if os.environ.get(env):
            return os.environ[env]
    cfg = config if config is not None else load_config()
    return str(cfg.get("api_key") or "")


def pkce_pair() -> tuple[str, str]:
    verifier = base64.urlsafe_b64encode(secrets.token_bytes(32)).decode("ascii").rstrip("=")
    challenge = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode("ascii")).digest()).decode("ascii").rstrip("=")
    return verifier, challenge


def build_auth_url(client_id: str, redirect_uri: str, state: str, challenge: str, scope: str = YOUTUBE_SCOPE) -> str:
    params = {
        "client_id": client_id,
        "redirect_uri": redirect_uri,
        "response_type": "code",
        "scope": scope,
        "access_type": "offline",
        "prompt": "consent",
        "state": state,
        "code_challenge": challenge,
        "code_challenge_method": "S256",
    }
    return AUTH_ENDPOINT + "?" + urllib.parse.urlencode(params)


def _token_request(fields: dict) -> dict:
    data = urllib.parse.urlencode(fields).encode("utf-8")
    req = urllib.request.Request(TOKEN_ENDPOINT, data=data, headers={"Content-Type": "application/x-www-form-urlencoded"})
    try:
        with urllib.request.urlopen(req, timeout=30) as resp:
            return json.loads(resp.read().decode("utf-8"))
    except urllib.error.HTTPError as e:
        body = e.read().decode("utf-8", "replace")
        try:
            err = json.loads(body)
            msg = err.get("error_description") or err.get("error") or body
        except json.JSONDecodeError:
            msg = body
        raise OAuthError(f"Google token endpoint returned HTTP {e.code}: {msg}") from e
    except urllib.error.URLError as e:
        raise OAuthError("Network error talking to Google: " + str(e.reason)) from e


def exchange_code(client_id: str, client_secret: str, code: str, verifier: str, redirect_uri: str) -> dict:
    fields = {
        "client_id": client_id,
        "code": code,
        "code_verifier": verifier,
        "grant_type": "authorization_code",
        "redirect_uri": redirect_uri,
    }
    if client_secret:
        fields["client_secret"] = client_secret
    return _token_request(fields)


def refresh_access_token(client_id: str, client_secret: str, refresh_token: str) -> dict:
    fields = {
        "client_id": client_id,
        "client_secret": client_secret,
        "refresh_token": refresh_token,
        "grant_type": "refresh_token",
    }
    return _token_request(fields)


def load_token(path: Path | None = None) -> dict:
    return _read_json(path or token_path())


def save_token(token: dict, path: Path | None = None) -> None:
    _write_json(path or token_path(), token)


def delete_token(path: Path | None = None) -> bool:
    p = path or token_path()
    try:
        p.unlink()
        return True
    except FileNotFoundError:
        return False


def token_is_valid(token: dict) -> bool:
    return bool(token.get("access_token")) and float(token.get("expires_at") or 0) > time.time() + 60


def get_access_token(client_id: str, client_secret: str, path: Path | None = None, force_refresh: bool = False) -> str | None:
    """Return a usable access token, refreshing it when needed. None if never logged in."""
    token = load_token(path)
    if not token:
        return None
    if not force_refresh and token_is_valid(token):
        return token["access_token"]
    refresh_token = token.get("refresh_token")
    if not refresh_token:
        return None
    try:
        fresh = refresh_access_token(client_id, client_secret, refresh_token)
    except OAuthError:
        return None
    token.update(fresh)
    token["refresh_token"] = fresh.get("refresh_token") or refresh_token
    token["expires_at"] = time.time() + float(fresh.get("expires_in") or 3600)
    token["client_id"] = client_id
    save_token(token, path)
    return token.get("access_token")


def login(client_id: str, client_secret: str, path: Path | None = None, open_browser: bool = True,
          timeout: float = 300.0, on_url=None, scope: str = YOUTUBE_SCOPE) -> dict:
    """Run the installed-app loopback OAuth flow and save the token."""
    verifier, challenge = pkce_pair()
    state = secrets.token_urlsafe(24)
    result: dict = {}
    done = threading.Event()

    class Handler(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            parsed = urllib.parse.urlparse(self.path)
            query = urllib.parse.parse_qs(parsed.query)
            if parsed.path != "/":
                self.send_response(404)
                self.end_headers()
                return
            if not done.is_set():
                result["query"] = {k: v[0] for k, v in query.items()}
                done.set()
            body = b"<html><body><h3>ytlive: sign-in received.</h3><p>You can close this window and return to the terminal.</p></body></html>"
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, *args):
            pass

    server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
    port = server.server_address[1]
    redirect_uri = f"http://127.0.0.1:{port}"
    auth_url = build_auth_url(client_id, redirect_uri, state, challenge, scope=scope)
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        if on_url:
            on_url(auth_url)
        else:
            print("Open this URL to sign in to YouTube:" + chr(10) + auth_url, flush=True)
        if open_browser and (os.environ.get("DISPLAY") or os.environ.get("WAYLAND_DISPLAY")):
            try:
                webbrowser.open(auth_url, new=2)
            except Exception:
                pass
        if not done.wait(timeout):
            raise OAuthError("Timed out waiting for the Google sign-in redirect.")
        query = result.get("query", {})
        if query.get("error"):
            raise OAuthError("Google returned an authorization error: " + query.get("error"))
        if query.get("state") != state:
            raise OAuthError("OAuth state mismatch; sign-in was not accepted.")
        code = query.get("code")
        if not code:
            raise OAuthError("Google did not return an authorization code.")
        fresh = exchange_code(client_id, client_secret, code, verifier, redirect_uri)
    finally:
        server.shutdown()
        server.server_close()
    token = dict(fresh)
    token["expires_at"] = time.time() + float(fresh.get("expires_in") or 3600)
    token["client_id"] = client_id
    token["obtained_at"] = time.time()
    save_token(token, path)
    return token
