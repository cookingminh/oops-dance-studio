"""Show HOW the cloud Supabase signs its JWTs (header + issuer/audience), never the token itself.

ES256/RS256 + a kid  -> API Gateway's built-in JWT authorizer can verify tokens (JWKS).
HS256                -> it cannot; we verify inside the Lambda instead (chat.py calls /auth/v1/user).
"""
import base64
import json
import urllib.request
from pathlib import Path

env = dict(line.split("=", 1) for line in (Path(__file__).resolve().parent.parent / ".env.cloud").read_text().split("\n")
           if "=" in line and not line.startswith("#"))
env = {k.strip(): v.strip() for k, v in env.items()}
req = urllib.request.Request(
    env["CLOUD_SUPABASE_URL"] + "/auth/v1/token?grant_type=password",
    data=json.dumps({"email": env["CLOUD_TEST_EMAIL"], "password": env["CLOUD_TEST_PASSWORD"]}).encode(),
    headers={"apikey": env["CLOUD_SUPABASE_ANON_KEY"], "Content-Type": "application/json"}, method="POST")
token = json.loads(urllib.request.urlopen(req, timeout=10).read())["access_token"]


def part(i):
    seg = token.split(".")[i]
    return json.loads(base64.urlsafe_b64decode(seg + "=" * (-len(seg) % 4)))


claims = part(1)
print("header:", part(0))
print("iss:", claims.get("iss"), "| aud:", claims.get("aud"), "| role:", claims.get("role"))
