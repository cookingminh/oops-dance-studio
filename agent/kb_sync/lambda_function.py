"""oops-kb-sync: keep the Bedrock Knowledge Base in step with the knowledge_articles table.

Supabase Database Webhook (INSERT / UPDATE / DELETE on knowledge_articles)
  -> this Lambda's Function URL, with the shared secret in the x-webhook-secret header
  -> published article: write published/<slug>.md (+ .metadata.json) to S3
     draft, unpublished or deleted article: remove those files
  -> start an ingestion job, so the Knowledge Base re-reads only what changed

The webhook pushes the row to us, so this function needs no Supabase credentials at all.
Never log article bodies: only ids, slugs, statuses and actions.
"""
import base64
import hmac
import json
import os
import time

import boto3

REGION = os.environ.get("AWS_REGION", "ap-southeast-2")
BUCKET = "oops-knowledge-063330696503"
PREFIX = "published/"
PARAMS = {
    "secret": "/oops/kb-sync-secret",                 # SecureString
    "kb_id": "/oops/knowledge-base-id",
    "data_source_id": "/oops/kb-published-data-source-id",
}

ssm = boto3.client("ssm", region_name=REGION)
s3 = boto3.client("s3", region_name=REGION)
bedrock_agent = boto3.client("bedrock-agent", region_name=REGION)
_cache: dict[str, str] = {}


def _param(name: str) -> str:
    if name not in _cache:  # read once per warm container
        _cache[name] = ssm.get_parameter(Name=PARAMS[name], WithDecryption=True)["Parameter"]["Value"]
    return _cache[name]


def _response(status: int, body: dict) -> dict:
    return {"statusCode": status, "headers": {"Content-Type": "application/json"}, "body": json.dumps(body)}


def _log(**fields) -> None:
    print(json.dumps(fields, ensure_ascii=False))


def _keys(slug: str) -> tuple[str, str]:
    return f"{PREFIX}{slug}.md", f"{PREFIX}{slug}.md.metadata.json"


def publish(article: dict) -> None:
    doc_key, meta_key = _keys(article["slug"])
    # The title goes on top so every chunk's file starts with what it is about
    text = f"# {article['title']}\n\n{article['body'].strip()}\n"
    meta = {"metadataAttributes": {"category": article["category"], "is_sample": False,
                                   "article_id": str(article["id"])}}
    s3.put_object(Bucket=BUCKET, Key=doc_key, Body=text.encode(), ContentType="text/markdown; charset=utf-8")
    s3.put_object(Bucket=BUCKET, Key=meta_key, Body=json.dumps(meta).encode(), ContentType="application/json")


def remove(article: dict) -> None:
    for key in _keys(article["slug"]):
        s3.delete_object(Bucket=BUCKET, Key=key)  # deleting a missing key is not an error in S3


def start_sync() -> str:
    """Only one ingestion job runs at a time per data source: if one is running, wait and retry."""
    for attempt in range(4):
        try:
            job = bedrock_agent.start_ingestion_job(knowledgeBaseId=_param("kb_id"),
                                                    dataSourceId=_param("data_source_id"))
            return job["ingestionJob"]["ingestionJobId"]
        except bedrock_agent.exceptions.ConflictException:
            _log(event="sync_busy", attempt=attempt + 1)
            time.sleep(10)
    raise RuntimeError("an ingestion job is still running; the change is in S3 and the next sync will pick it up")


def lambda_handler(event, context):
    headers = {k.lower(): v for k, v in (event.get("headers") or {}).items()}
    if not hmac.compare_digest(headers.get("x-webhook-secret", ""), _param("secret")):
        _log(event="rejected", reason="bad secret")
        return _response(401, {"error": "unauthorized"})

    raw = event.get("body") or "{}"
    if event.get("isBase64Encoded"):
        raw = base64.b64decode(raw).decode()
    payload = json.loads(raw)
    if payload.get("table") != "knowledge_articles":
        return _response(400, {"error": "unexpected table"})

    kind = payload.get("type")                      # INSERT | UPDATE | DELETE
    new, old = payload.get("record"), payload.get("old_record")
    was_published = bool(old and old.get("status") == "published")
    is_published = bool(new and new.get("status") == "published")

    if is_published:
        publish(new)
        action = "published"
    elif was_published:
        remove(old if kind == "DELETE" else new)
        action = "removed"
    else:
        _log(event="skipped", type=kind, reason="draft only, nothing in S3 changes")
        return _response(200, {"action": "skipped"})

    article = new or old
    job_id = start_sync()
    _log(event=action, type=kind, article_id=article["id"], slug=article["slug"], ingestion_job=job_id)
    return _response(200, {"action": action, "ingestion_job": job_id})
