"""Chat flow: the customer's app calls us right after the customer sends a message in the support chat.

1. Supabase Auth confirms who owns the token (API Gateway may have checked it already).
2. With the CUSTOMER's token we read the thread and its last messages: RLS proves it is theirs.
3. The agent answers with the conversation as history, its tools still scoped to this customer.
4. The reply is written by the AI bot account through support_ai_reply: the customer can never write
   a message that claims to come from the assistant.
"""
import time

import config
from agent import run_conversation
from supabase_client import get_user, rpc, select, sign_in_session

HISTORY_LIMIT = 12   # last messages sent to the model: enough context, bounded cost
MAX_BODY = 2000      # support_messages.body limit
_bot = {"token": None, "expires_at": 0}


def _bot_token() -> str:
    """Sign the bot in once, reuse its token while warm, refresh a minute before it expires."""
    if time.time() > _bot["expires_at"] - 60:
        session = sign_in_session(config.get("AI_BOT_EMAIL"), config.get("AI_BOT_PASSWORD"))
        _bot.update(token=session["access_token"], expires_at=session["expires_at"])
    return _bot["token"]


def to_bedrock_messages(rows: list) -> list:
    """support_messages rows (oldest first) -> Bedrock messages. Staff and system rows are left out:
    the assistant is switched off for a thread once staff take over."""
    messages = []
    for r in rows:
        role = {"customer": "user", "ai": "assistant"}.get(r["sender_kind"])
        if not role:
            continue
        text = r.get("body") or "[Khách gửi một ảnh]"
        if messages and messages[-1]["role"] == role:  # Bedrock needs user/assistant to alternate
            messages[-1]["content"][0]["text"] += "\n" + text
        else:
            messages.append({"role": role, "content": [{"text": text}]})
    while messages and messages[0]["role"] != "user":  # must start with the customer
        messages.pop(0)
    return messages


def handle(thread_id: int, jwt: str) -> tuple[int, dict]:
    user = get_user(jwt)
    threads = select("support_threads",
                     f"id=eq.{thread_id}&select=id,customer_id,status,assigned_to,ai_enabled", jwt)
    # RLS lets staff read every thread: insist the caller is the customer of THIS thread
    if not threads or threads[0]["customer_id"] != user["id"]:
        return 404, {"error": "thread not found"}
    thread = threads[0]
    if thread["status"] == "closed" or not thread["ai_enabled"] or thread["assigned_to"]:
        return 200, {"action": "skipped", "reason": "assistant is off for this thread"}

    rows = select("support_messages",
                  f"thread_id=eq.{thread_id}&select=id,sender_kind,body&order=id.desc&limit={HISTORY_LIMIT}", jwt)
    rows.reverse()
    if not rows or rows[-1]["sender_kind"] != "customer":
        return 200, {"action": "skipped", "reason": "no new customer message"}

    trace = run_conversation(to_bedrock_messages(rows), jwt)
    result = rpc("support_ai_reply", {
        "p_thread": thread_id,
        "p_reply_to": rows[-1]["id"],  # lets the database drop a duplicate or stale reply
        "p_body": (trace["answer"] or "")[:MAX_BODY],
        "p_handoff": trace["handoff"],
    }, _bot_token())
    return 200, {"action": "replied", "handoff": trace["handoff"], "result": result}
