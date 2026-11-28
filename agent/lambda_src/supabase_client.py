"""Every call to Supabase goes through here. Always pass the customer's JWT so RLS applies."""
import json
import urllib.error
import urllib.request

import config


def _request(method: str, path: str, jwt: str | None = None, body=None):
    headers = {"apikey": config.get("SUPABASE_ANON_KEY"), "Content-Type": "application/json"}
    if jwt:
        headers["Authorization"] = f"Bearer {jwt}"  # who is calling -> RLS applies to this user
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(config.get("SUPABASE_URL") + path, data=data, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=10) as resp:
            raw = resp.read()
            return json.loads(raw) if raw else None
    except urllib.error.HTTPError as e:
        raise RuntimeError(f"Supabase {e.code}: {e.read().decode()}") from None


def sign_in_session(email: str, password: str) -> dict:
    """Password sign-in. Returns access_token, expires_at (unix seconds), user..."""
    return _request("POST", "/auth/v1/token?grant_type=password", body={"email": email, "password": password})


def sign_in(email: str, password: str) -> str:
    """Local testing only. On Lambda the customer's JWT comes from their request."""
    return sign_in_session(email, password)["access_token"]


def get_user(jwt: str) -> dict:
    """Ask Supabase Auth who owns this token. Raises RuntimeError (401) if it is invalid or expired."""
    return _request("GET", "/auth/v1/user", jwt=jwt)


def rpc(name: str, params: dict, jwt: str | None = None):
    return _request("POST", f"/rest/v1/rpc/{name}", jwt=jwt, body=params)


def select(table: str, query: str, jwt: str | None = None):
    return _request("GET", f"/rest/v1/{table}?{query}", jwt=jwt)
