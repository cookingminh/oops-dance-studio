# Assistant in the support chat (tier 5): database and frontend spec

Product decision: the assistant answers first, at any hour. Staff take over when the customer asks for a person,
when the assistant hands over, or when staff join the conversation. Afterwards the assistant stays silent in it.

## Flow

```
customer sends a message (support_start / support_send, as today)
  -> app POSTs {thread_id} to the agent API with the customer's access token
  -> Lambda (agent/lambda_src/chat.py): verifies the token, reads the thread with the CUSTOMER's token (RLS),
     answers with the last 12 messages as history
  -> Lambda signs in as the AI bot account and calls public.support_ai_reply(...)
  -> Realtime delivers the 'ai' message to the open chat window (the UI already renders sender_kind 'ai')
```

The customer never writes 'ai' messages; only the bot account can, and only through the RPC below. No secret
(service_role) key is involved anywhere.

## Database (one migration in supabase/migrations, follow the existing conventions)

1. `support_threads.ai_enabled boolean not null default true`. Readable like the other columns.
2. The bot identity: a private config the RPC checks, e.g. `private.ai_config (id smallint primary key default 1
   check (id = 1), bot_user_id uuid references public.profiles (id))`, not exposed through the API.
   The bot is an ordinary auth user created in the dashboard; its id is inserted by hand (not in a migration).
   The bot must gain no other rights: it stays an ordinary non-staff profile.
3. `public.support_ai_reply(p_thread bigint, p_reply_to bigint, p_body text, p_handoff boolean default false)
   returns text`, security definer, `set search_path = ''`:
   - `FORBIDDEN` unless `auth.uid()` is the configured bot.
   - Returns `'skipped'` (no insert) when the thread is closed, `ai_enabled` is false, `assigned_to` is set,
     `p_reply_to` is not the newest customer message of the thread, or an 'ai' message already exists after
     `p_reply_to` (duplicate or stale call: the customer wrote again, or two calls raced).
   - Otherwise inserts the message (`sender_kind 'ai'`, `sender_id` the bot, `sender_name` 'Trợ lý Oops',
     body as given, within the existing length check), updates `last_message_at`, and returns `'replied'`.
   - The assistant answered, so the customer is no longer waiting: clear `waiting_since` unless `p_handoff`.
   - With `p_handoff`: set `ai_enabled = false`, set `waiting_since` to now (so the thread is first in the Inbox),
     add a system note for the hand-over (new `event` value, worded in both languages in the UI like the others;
     outside support hours the note says staff carry on when support opens), log it on the Activity page
     (area 'support'), return `'handed_over'`.
   - grant execute to authenticated (the bot check is inside); revoke from anon.
4. Staff taking over switches the assistant off: `support_claim` and a staff `support_send` set
   `ai_enabled = false` for that thread.
5. Hours: while a thread's assistant is on, customers may start and continue conversations at any hour.
   Staff rules and the closing-time behaviour of threads handled by staff stay as they are.
   A new conversation started outside support hours must not show "closed" to the customer any more.
6. Tests in the project's existing style: only the bot can call `support_ai_reply`; a customer cannot insert
   'ai' messages; stale and duplicate replies are skipped; hand-over switches the assistant off and puts the thread
   in the Inbox; claim or a staff message switches it off; customers can write outside hours while it is on.

## Frontend

- `VITE_AGENT_API_URL` (the API Gateway URL, not secret, but never commit `.env` files).
- After `support_start` / `support_send` succeeds, POST `{thread_id}` to `${VITE_AGENT_API_URL}/chat` with
  `Authorization: Bearer <session access_token>`. Fire and forget: the reply arrives by Realtime.
- While waiting, show "Trợ lý đang trả lời…" in the thread (reuse the typing indicator); stop when an 'ai' or
  'staff' message arrives or after 30 s.
- 503 (assistant busy) or any error: show a small notice that staff will answer, never block the chat.
- Do not call the API when the thread has `ai_enabled = false` or `assigned_to` set.
- Staff Inbox: show which threads the assistant handled and which were handed over (badge), no other changes.

## Out of scope here

API Gateway, the Lambda and its IAM role (agent/), deploying the frontend to Vercel.
