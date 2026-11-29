"""Check that the AI bot can sign in to the CLOUD Supabase with the credentials stored in SSM.

Prints only the result and the bot's role, never the email or the password.
"""
import json
import urllib.error
import urllib.request
from pathlib import Path

import boto3

env = {}
for line in (Path(__file__).resolve().parent.parent / ".env.cloud").read_text().splitlines():
    if "=" in line and not line.startswith("#"):
        k, v = line.split("=", 1)
        env[k.strip()] = v.strip()

ssm = boto3.Session(profile_name="oops", region_name="ap-southeast-2").client("ssm")
email = ssm.get_parameter(Name="/oops/ai-bot-email")["Parameter"]["Value"]
password = ssm.get_parameter(Name="/oops/ai-bot-password", WithDecryption=True)["Parameter"]["Value"]
print(f"email in SSM: {len(email)} chars, has spaces: {email != email.strip()}, has '@': {'@' in email}")
print(f"password in SSM: {len(password)} chars, has spaces or newlines: {password != password.strip()}")

req = urllib.request.Request(
    env["CLOUD_SUPABASE_URL"] + "/auth/v1/token?grant_type=password",
    data=json.dumps({"email": email, "password": password}).encode(),
    headers={"apikey": env["CLOUD_SUPABASE_ANON_KEY"], "Content-Type": "application/json"}, method="POST")
try:
    with urllib.request.urlopen(req, timeout=10) as resp:
        user = json.loads(resp.read())["user"]
        print("sign-in OK | app role:", user.get("role"), "| confirmed:", bool(user.get("email_confirmed_at")))
except urllib.error.HTTPError as e:
    print("sign-in FAILED:", e.code, json.loads(e.read()).get("error_code"))
