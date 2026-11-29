"""Send a fake Supabase webhook to the kb-sync Function URL, as Supabase would.

Usage:
  python scripts/fake_webhook.py publish     # writes published/test-webhook-article.md and starts a sync
  python scripts/fake_webhook.py unpublish   # removes it again
  python scripts/fake_webhook.py badsecret   # must answer 401
"""
import json
import os
import sys
import urllib.error
import urllib.request

import boto3

session = boto3.Session(profile_name="oops", region_name="ap-southeast-2")
url = session.client("lambda").get_function_url_config(FunctionName=os.environ.get("OOPS_KB_SYNC_FUNCTION", "oops-assistant-kb-sync"))["FunctionUrl"]
secret = session.client("ssm").get_parameter(Name="/oops/kb-sync-secret", WithDecryption=True)["Parameter"]["Value"]

article = {"id": 999999, "slug": "test-webhook-article", "title": "Bài thử webhook", "category": "faq",
           "body": "Đây là bài thử để kiểm tra đường ống đồng bộ. Mật mã kiểm tra: OOPS-PING-42.",
           "status": "published"}
mode = sys.argv[1] if len(sys.argv) > 1 else "publish"
if mode == "publish":
    payload = {"type": "UPDATE", "table": "knowledge_articles", "schema": "public",
               "record": article, "old_record": {**article, "status": "draft"}}
else:
    payload = {"type": "UPDATE", "table": "knowledge_articles", "schema": "public",
               "record": {**article, "status": "draft"}, "old_record": article}

req = urllib.request.Request(url, data=json.dumps(payload).encode(), method="POST", headers={
    "Content-Type": "application/json",
    "x-webhook-secret": "wrong" if mode == "badsecret" else secret,
})
try:
    with urllib.request.urlopen(req, timeout=70) as resp:
        print(resp.status, resp.read().decode())
except urllib.error.HTTPError as e:
    print(e.code, e.read().decode())
