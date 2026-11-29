"""Call the chat API through API Gateway, as the Oops app will.

Usage:
  python scripts/call_chat_api.py notoken          # API Gateway must answer 401 without invoking the Lambda
  python scripts/call_chat_api.py badtoken         # 401 too
  python scripts/call_chat_api.py <thread_id>      # signs in the TEST account (agent/.env.cloud) and calls /chat
  python scripts/call_chat_api.py tampered         # real token, payload edited (exp + 1 year), old signature: 401
  python scripts/call_chat_api.py algnone          # real payload, header says "alg": "none", no signature: 401
The API URL is looked up by name at run time, so it is never written in the repo.
"""
import base64
import json
import os
import sys
import urllib.error
import urllib.request
from pathlib import Path

import boto3

API_NAME = os.environ.get("OOPS_API_NAME", "oops-agent-api")  # SAM stack: oops-assistant
session = boto3.Session(profile_name="oops", region_name="ap-southeast-2")
api = next(a for a in session.client("apigatewayv2").get_apis()["Items"] if a["Name"] == API_NAME)
url = api["ApiEndpoint"] + "/chat"

arg = sys.argv[1] if len(sys.argv) > 1 else "notoken"
headers = {"Content-Type": "application/json"}
thread_id = 0
def b64(obj) -> str:
    return base64.urlsafe_b64encode(json.dumps(obj, separators=(",", ":")).encode()).decode().rstrip("=")


def unb64(seg: str) -> dict:
    return json.loads(base64.urlsafe_b64decode(seg + "=" * (-len(seg) % 4)))


if arg == "badtoken":
    headers["Authorization"] = "Bearer not-a-real-token"
elif arg != "notoken":
    env = {}
    for line in (Path(__file__).resolve().parent.parent / ".env.cloud").read_text().splitlines():
        if "=" in line and not line.startswith("#"):
            k, v = line.split("=", 1)
            env[k.strip()] = v.strip()
    req = urllib.request.Request(
        env["CLOUD_SUPABASE_URL"] + "/auth/v1/token?grant_type=password",
        data=json.dumps({"email": env["CLOUD_TEST_EMAIL"], "password": env["CLOUD_TEST_PASSWORD"]}).encode(),
        headers={"apikey": env["CLOUD_SUPABASE_ANON_KEY"], "Content-Type": "application/json"}, method="POST")
    token = json.loads(urllib.request.urlopen(req, timeout=10).read())["access_token"]
    header_seg, payload_seg, signature_seg = token.split(".")
    if arg == "tampered":    # the attacker edits the readable payload but cannot re-sign it
        payload = unb64(payload_seg)
        payload["exp"] += 365 * 24 * 3600
        token = f"{header_seg}.{b64(payload)}.{signature_seg}"
    elif arg == "algnone":   # classic attack: claim the token needs no signature
        token = f"{b64({'alg': 'none', 'typ': 'JWT'})}.{payload_seg}."
    headers["Authorization"] = "Bearer " + token
    thread_id = 999999 if arg in ("tampered", "algnone") else int(arg)

req = urllib.request.Request(url, data=json.dumps({"thread_id": thread_id}).encode(), headers=headers, method="POST")
try:
    with urllib.request.urlopen(req, timeout=35) as resp:
        print(resp.status, resp.read().decode())
except urllib.error.HTTPError as e:
    print(e.code, e.read().decode())
