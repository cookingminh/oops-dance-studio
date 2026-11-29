"""Lambda entry point. Two ways in:

* API Gateway (HTTP API): the Oops app, after the customer sends a chat message.
    POST /chat   Authorization: Bearer <customer JWT>   {"thread_id": 123}
* Direct invoke (scripts/invoke_cloud.py, tests): {"question": ..., "access_token": ...}

Never print the event or headers: they contain the customer's JWT.
"""
import json

from botocore.exceptions import ClientError

import chat
from agent import run

MAX_QUESTION_CHARS = 1000
BUSY = "Trợ lý đang hơi đông khách, bạn thử lại sau ít phút nhé!"


def _response(status: int, body: dict) -> dict:
    return {"statusCode": status, "headers": {"Content-Type": "application/json"},
            "body": json.dumps(body, ensure_ascii=False)}


def _from_api_gateway(event) -> dict:
    headers = {k.lower(): v for k, v in (event.get("headers") or {}).items()}
    auth = headers.get("authorization", "")
    jwt = auth[7:] if auth.lower().startswith("bearer ") else ""
    try:
        thread_id = int(json.loads(event.get("body") or "{}").get("thread_id"))
    except (TypeError, ValueError):
        return _response(400, {"error": "thread_id is required"})
    if not jwt:
        return _response(401, {"error": "missing token"})
    try:
        status, body = chat.handle(thread_id, jwt)
    except RuntimeError as e:  # Supabase said no: bad or expired token, or a query error
        detail = str(e)
        print(json.dumps({"error": "supabase", "detail": detail[:160]}, ensure_ascii=False))
        if detail.startswith(("Supabase 401", "Supabase 403")):  # Auth rejects bad tokens with 401 or 403
            return _response(401, {"error": "invalid token"})
        return _response(502, {"error": "upstream"})
    print(json.dumps({"chat": body.get("action"), "thread": thread_id, "handoff": body.get("handoff")}))
    return _response(status, body)


def _direct(event) -> dict:
    question = (event.get("question") or "").strip()
    jwt = event.get("access_token")
    if not question or not jwt:
        return _response(400, {"error": "question and access_token are required"})
    if len(question) > MAX_QUESTION_CHARS:
        return _response(400, {"error": "question is too long"})
    trace = run(question, jwt)
    return _response(200, {"answer": trace["answer"], "handoff": trace["handoff"]})


def lambda_handler(event, context):
    try:
        return _from_api_gateway(event) if "requestContext" in event else _direct(event)
    except ClientError as e:
        code = e.response.get("Error", {}).get("Code", "Unknown")
        print(json.dumps({"error": "bedrock", "code": code}))
        if code in ("ThrottlingException", "ServiceUnavailableException"):
            return _response(503, {"error": "busy", "answer": BUSY})
        raise
