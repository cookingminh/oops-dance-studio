"""End-to-end test of the chat assistant without the frontend, on the CLOUD project, as the TEST account.

1. Signs in the test account (agent/.env.cloud)
2. Sends the question into its support chat (support_start, or support_send if a chat is already open)
3. Calls POST /chat on API Gateway, as the app does
4. Waits for the assistant's message to arrive in the thread and prints it

Usage: python scripts/chat_e2e.py "Đi tập cần mang gì?"
"""
import json
import os
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

import boto3

env = {}
for line in (Path(__file__).resolve().parent.parent / ".env.cloud").read_text().splitlines():
    if "=" in line and not line.startswith("#"):
        k, v = line.split("=", 1)
        env[k.strip()] = v.strip()
BASE, KEY = env["CLOUD_SUPABASE_URL"], env["CLOUD_SUPABASE_ANON_KEY"]


def call(method, url, body=None, token=None, extra=None):
    headers = {"apikey": KEY, "Content-Type": "application/json", **(extra or {})}
    if token:
        headers["Authorization"] = f"Bearer {token}"
    req = urllib.request.Request(url, data=json.dumps(body).encode() if body is not None else None,
                                 headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=40) as resp:
            raw = resp.read()
            return resp.status, (json.loads(raw) if raw else None)
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode()


question = " ".join(sys.argv[1:]) or "Đi tập cần mang gì?"
_, session = call("POST", f"{BASE}/auth/v1/token?grant_type=password",
                  {"email": env["CLOUD_TEST_EMAIL"], "password": env["CLOUD_TEST_PASSWORD"]})
token = session["access_token"]

_, open_threads = call("GET", f"{BASE}/rest/v1/support_threads?status=neq.closed&select=id,ai_enabled,assigned_to",
                       token=token)
if open_threads:
    thread = open_threads[0]
    print(f"Open chat #{thread['id']} (ai_enabled={thread['ai_enabled']}, assigned_to={thread['assigned_to']})")
    status, msg = call("POST", f"{BASE}/rest/v1/rpc/support_send", {"p_thread": thread["id"], "p_body": question}, token)
    thread_id, sent_id = thread["id"], (msg or {}).get("id") if isinstance(msg, dict) else None
else:
    status, thread = call("POST", f"{BASE}/rest/v1/rpc/support_start", {"p_category": "other", "p_body": question}, token)
    thread_id, sent_id = thread["id"], None
    print(f"New chat #{thread_id}")
print("send:", status)
if status >= 400:
    print("Supabase refused the message:", thread if not open_threads else msg)
    sys.exit(1)

api = next(a for a in boto3.Session(profile_name="oops", region_name="ap-southeast-2")
           .client("apigatewayv2").get_apis()["Items"] if a["Name"] == os.environ.get("OOPS_API_NAME", "oops-assistant"))
started = time.time()
status, body = call("POST", api["ApiEndpoint"] + "/chat", {"thread_id": thread_id}, token)
print(f"POST /chat: {status} {body}  ({time.time() - started:.1f}s)")

for _ in range(15):  # the reply is in the database already; poll briefly in case of a gateway timeout
    _, rows = call("GET", f"{BASE}/rest/v1/support_messages?thread_id=eq.{thread_id}&sender_kind=eq.ai"
                          f"&select=id,body,created_at&order=id.desc&limit=1", token=token)
    if rows and (sent_id is None or rows[0]["id"] > sent_id):
        print("\nTrợ lý:\n" + rows[0]["body"])
        break
    time.sleep(2)
else:
    print("No assistant message yet: check aws logs tail /aws/lambda/oops-assistant-agent")
