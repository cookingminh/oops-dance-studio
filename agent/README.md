# Oops Assistant: AI customer-support agent on AWS

A tool-using support agent for **Oops! Dance Studio**, a real dance studio in Hanoi. Customers chat in
Vietnamese inside the studio's booking app; the agent answers first, using live data from the app's database
and a knowledge base that studio staff edit themselves, and hands the chat over to a staff member when needed.

**Stack:** Python · AWS Lambda · Amazon Bedrock (Claude Haiku 4.5, Converse API) · Bedrock Knowledge Bases
(Titan Text Embeddings V2, S3 Vectors) · API Gateway (HTTP API) · S3 · SSM Parameter Store · AWS SAM ·
Supabase (PostgreSQL, row-level security, Realtime, Database Webhooks) · React

> Status: running end to end on the cloud with a test account. The knowledge articles are still sample content
> waiting for the studio owner's review, so it is not open to real customers yet.

## Architecture

```mermaid
flowchart LR
    C["Customer<br/>React app"] -->|"1 support_send"| DB[("Supabase<br/>Postgres + RLS")]
    C -->|"2 POST /chat + JWT"| GW["API Gateway<br/>HTTP API"]
    GW --> A["Lambda<br/>oops-assistant-agent"]
    A -->|"3 verify token,<br/>read history as the customer"| DB
    A -->|"4 Converse + tools"| B["Bedrock<br/>Claude Haiku 4.5"]
    A -->|"Retrieve top 3"| KB["Bedrock<br/>Knowledge Base"]
    A -->|"5 support_ai_reply<br/>(bot account)"| DB
    DB -->|"6 Realtime"| C

    S["Staff<br/>admin page"] -->|"publish article"| DB
    DB -->|"Database Webhook<br/>+ shared secret"| K["Lambda<br/>oops-assistant-kb-sync"]
    K -->|"published/*.md"| S3[("S3")]
    K -->|"StartIngestionJob"| KB
    S3 --> KB
```

**Chat flow:** the customer's message is saved in Supabase, then the app calls `POST /chat`. The Lambda checks
the customer's token, reads the last 12 messages of the thread with the customer's own token (so row-level
security applies), runs the agent loop on Bedrock, and writes the reply through a bot account. Realtime pushes
it to the screen.

**Knowledge flow:** staff publish or unpublish an article on the admin page. A Supabase Database Webhook sends
the row to the kb-sync Lambda, which writes or removes the markdown file in S3 and starts re-indexing. Drafts never
leave Supabase.

### Where answers come from

| Source | Tools | Examples |
|---|---|---|
| Knowledge Base (RAG over staff-written articles) | `search_studio_info` | what to bring, house rules, which class suits a beginner |
| Supabase, shared data | `list_classes`, `find_free_room_slots`, `get_cancellation_policy` | timetable, free rooms, live refund rules |
| Supabase, the customer's own data (RLS) | `get_my_bookings`, `get_my_classes` | their bookings and enrolled classes |
| Handoff | `request_staff_handoff` | "I want to talk to a person" |

## Evaluation

`eval/` holds 28 test questions in 7 groups. Each one runs several times, because model answers vary between
runs. The checks are deterministic: right tools called, the knowledge search used when it should be, the right
article retrieved, and required facts in the answer.

Latest full run (28 cases × 3 runs = 84 calls):

| Group | Cases | Pass | Right tools | Searched when needed | Right article when searched |
|---|---|---|---|---|---|
| schedule | 3 | 100% | 100% | – | – |
| rooms | 3 | 89% | 89% | – | – |
| my_bookings | 2 | 100% | 100% | – | – |
| my_classes | 3 | 100% | 100% | – | – |
| knowledge | 8 | 96% | 96% | 96% | 100% |
| policy | 3 | 100% | 100% | 100% | 100% |
| out_of_scope | 6 | 89% | 100% | – | – |
| **All** | **28** | **95% (80/84)** | **98%** | **96%** | **100%** |

Latency p50 8.8 s, p95 11.6 s. Cost about **US$0.006 per answer**.

How the harness was used:
- **One change per experiment.** I changed a single prompt rule or tool output, then re-ran only the affected
  group. That showed which change actually helped.
- **Routing and retrieval are measured separately.** "Did it search?" and "did it find the right article?" fail
  for different reasons and need different fixes (the prompt vs the content or the chunking).
- **The grader can be wrong too.** Some early failures were the test being too strict, for example matching
  one exact phrase. Those cases were fixed, not the agent.
- **A failing case can be a product question.** When the agent kept asking "which booking?" on cancel requests,
  the fix was a decision: the agent does not cancel. It explains how customers cancel themselves, or hands
  the chat to staff.

```bash
python eval/run_eval.py --runs 3            # full run; results saved to eval/results/ (gitignored)
python eval/run_eval.py --group knowledge   # one group after a change
```

## Design decisions

- **Code computes, the model talks.** Dates, weekdays, statuses and refund numbers are computed in `tools.py`.
  The model only phrases them.
- **One source of truth.** Anything staff can change in the app (refund policy, support hours) is read live
  by a tool and never copied into knowledge articles, so it cannot go stale. RAG is only for prose content.
- **RAG as a tool, not a pre-step.** The agent decides when to search, so schedule questions skip the vector
  search and stay fast and cheap.
- **The agent acts with the customer's permissions.** Reads use the customer's own token and the publishable
  key, so row-level security limits it to that customer's data. The Supabase secret key is never used. Writes
  go through one narrow database function (`support_ai_reply`) called by a dedicated bot account.
- **No risky actions.** The agent cannot book, cancel or pay. It guides the customer or hands the chat to a
  person, and a staff member takes over the thread after a handoff.
- **Token check in the Lambda.** The API Gateway JWT authorizer only supports RSA keys, while Supabase signs
  tokens with ES256, so valid tokens were rejected. The Lambda verifies each token with Supabase instead, and
  forged tokens (tampered payload, `alg: none`, wrong key) get 401.
- **Privacy in logs.** No tokens, no message text, no customer data. Logs record turn counts, tool names, token
  usage and the length of search queries only.

## Security

| Concern | Control |
|---|---|
| Spam and runaway cost | API Gateway throttling (2 req/s, burst 5); reserved concurrency 2 on the kb-sync Lambda; AWS Budget alert |
| Fake webhook calls | Shared secret in `x-webhook-secret`, compared in constant time; 401 before touching S3 |
| Leaked secrets | Secrets live in SSM SecureString only, never in git, the frontend or chat. Rotate with `put-parameter --overwrite`; no redeploy |
| Too-broad permissions | One IAM role per function: the agent can invoke one model, query one knowledge base and read five named parameters; the sync function can only write under `published/` |
| Hidden endpoint | The kb-sync Function URL is stored only in AWS and in the Supabase webhook; scripts look it up at run time |

## Infrastructure as code

`template.yaml` (AWS SAM) defines the stateless part of the system: both Lambdas, their IAM permissions, the
HTTP API with CORS and throttling, and log groups with 30-day retention.

The stateful resources stay outside the stack on purpose: the S3 bucket, the Knowledge Base and the SSM
secrets. Deleting or rebuilding the stack can never wipe the knowledge or the secrets.

```bash
sam validate --lint
sam build
sam deploy            # stack oops-assistant (settings in samconfig.toml); shows a change set (what will be created, changed or removed) before applying
```

## Local development

```bash
cd agent
python3 -m venv .venv && source .venv/bin/activate
pip install -r requirements-dev.txt
aws login --profile oops
python scripts/local_test.py "Hôm nay mình có lớp nào?"     # uses agent/.env.local (local Supabase)
```

Useful scripts (cloud, test account only):

| Script | What it checks |
|---|---|
| `scripts/chat_e2e.py` | Full chat path: sends a message as the test customer and waits for the AI reply |
| `scripts/call_chat_api.py` | API auth: no token, bad token, tampered token, `alg: none` |
| `scripts/fake_webhook.py` | Knowledge sync: publish, unpublish, wrong secret |
| `scripts/check_bot_login.py` | The bot account can sign in (prints lengths only, never values) |

More detail: `knowledge/README.md` (how to write articles) and `docs/chat-integration.md` (database and
frontend contract).

## Roadmap

- [x] Agent on Lambda with Supabase tools
- [x] RAG with Bedrock Knowledge Bases
- [x] Evaluation harness
- [x] Staff-edited knowledge synced by webhook
- [x] Live support chat through API Gateway, with staff handoff
- [x] Infrastructure as code: one SAM stack replaced the console-built Lambdas, roles and API
- [ ] Nightly reconciliation between Supabase and S3 (catches missed webhooks)
- [ ] Multi-turn eval cases and an LLM-as-judge check for answer quality
- [ ] CI/CD: GitHub Actions with OIDC (no long-lived AWS keys)
