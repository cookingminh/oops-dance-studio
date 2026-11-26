"""Evaluate the agent on eval/cases.json against the LOCAL Supabase (agent/.env.local, demo account).

Every case runs several times because the model does not answer the same way each time.
Checks are deterministic (no LLM judge yet):
  tools    every expect_tools was called, no forbid_tools was called, expect_input matched
  sources  at least one expect_sources file was among the retrieved passages (RAG hit)
  content  must_include_any / must_not_include_any on the answer (case-insensitive)

Usage:
  python eval/run_eval.py                 # all cases, 3 runs each
  python eval/run_eval.py --runs 1 --only rag-bring,policy-refund
  python eval/run_eval.py --list          # show the cases and resolved dates, call nothing
"""
import argparse
import json
import statistics
import sys
import time
from datetime import timedelta
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / "lambda_src"))

PRICE_IN, PRICE_OUT = 1.00 / 1_000_000, 5.00 / 1_000_000  # Claude Haiku 4.5, USD per token
DAY_INDEX = {"monday": 0, "tuesday": 1, "wednesday": 2, "thursday": 3, "friday": 4, "saturday": 5, "sunday": 6}


def resolve(value, today):
    """Turn placeholders such as $tomorrow or $this_saturday into ISO dates (studio time)."""
    if not isinstance(value, str) or not value.startswith("$"):
        return value
    name = value[1:]
    if name == "today":
        return today.isoformat()
    if name == "tomorrow":
        return (today + timedelta(days=1)).isoformat()
    if name.startswith("this_"):  # the coming weekday, today included
        target = DAY_INDEX[name[5:]]
        return (today + timedelta(days=(target - today.weekday()) % 7)).isoformat()
    raise ValueError(f"Unknown placeholder {value}")


def check(case, trace, today):
    called = [t["name"] for t in trace["tools"]]
    problems = []
    for name in case.get("expect_tools", []):
        if name not in called:
            problems.append(f"missing tool {name}")
    for name in case.get("forbid_tools", []):
        if name in called:
            problems.append(f"forbidden tool {name}")
    for name, wanted in case.get("expect_input", {}).items():
        inputs = [t["input"] for t in trace["tools"] if t["name"] == name]
        want = {k: resolve(v, today) for k, v in wanted.items()}
        if inputs and not any(all(i.get(k) == v for k, v in want.items()) for i in inputs):
            problems.append(f"{name} input {inputs} != {want}")
    tools_ok = not problems

    sources_ok = searched = None
    if case.get("expect_sources"):
        searched = "search_studio_info" in called  # routing: did the model decide to look it up?
        sources_ok = any(s in trace["sources"] for s in case["expect_sources"]) if searched else None
        if not searched:
            problems.append("did not search the knowledge base")
        elif not sources_ok:  # retrieval: the search ran but missed the right file
            problems.append(f"sources {sorted(set(trace['sources']))} miss {case['expect_sources']}")

    answer = (trace["answer"] or "").lower()
    content_ok = True
    if case.get("must_include_any") and not any(w.lower() in answer for w in case["must_include_any"]):
        content_ok = False
        problems.append(f"answer lacks any of {case['must_include_any']}")
    for w in case.get("must_not_include_any", []):
        if w.lower() in answer:
            content_ok = False
            problems.append(f"answer contains '{w}'")

    passed = tools_ok and content_ok and searched is not False and sources_ok is not False
    return {"passed": passed, "tools_ok": tools_ok, "searched": searched, "sources_ok": sources_ok,
            "content_ok": content_ok,
            "markdown": "**" in answer or "##" in answer, "problems": problems}


def pct(values):
    values = [v for v in values if v is not None]
    return f"{100 * sum(values) / len(values):.0f}%" if values else "-"


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--runs", type=int, default=3)
    parser.add_argument("--only", default="", help="comma-separated case ids")
    parser.add_argument("--group", default="", help="comma-separated groups, e.g. knowledge,out_of_scope")
    parser.add_argument("--list", action="store_true")
    parser.add_argument("--pause", type=float, default=3.0,
                        help="seconds to wait between agent calls (new accounts have low Bedrock quotas)")
    args = parser.parse_args()

    cases = json.loads((HERE / "cases.json").read_text())
    if args.only:
        wanted = set(args.only.split(","))
        cases = [c for c in cases if c["id"] in wanted]
    if args.group:
        groups = set(args.group.split(","))
        cases = [c for c in cases if c["group"] in groups]

    from datetime import datetime
    from zoneinfo import ZoneInfo
    today = datetime.now(ZoneInfo("Asia/Ho_Chi_Minh")).date()

    if args.list:
        for c in cases:
            inputs = {n: {k: resolve(v, today) for k, v in w.items()} for n, w in c.get("expect_input", {}).items()}
            print(f"{c['id']:<24} {c['group']:<13} {c['question']}  {inputs or ''}")
        print(f"\n{len(cases)} cases x {args.runs} runs = {len(cases) * args.runs} agent calls (studio date {today})")
        return

    import os
    from agent import run  # imported late so --list works without AWS credentials
    from supabase_client import sign_in

    jwt = sign_in(os.environ["DEMO_EMAIL"], os.environ["DEMO_PASSWORD"])
    records = []
    for c in cases:
        for i in range(args.runs):
            if records:
                time.sleep(args.pause)
            started = time.perf_counter()
            try:
                trace = run(c["question"], jwt)
            except Exception as e:  # keep going: one failed call must not lose the whole run
                trace = {"answer": None, "tools": [], "sources": [], "input_tokens": 0, "output_tokens": 0}
                print(f"[ERROR] {c['id']} run {i + 1}: {type(e).__name__}: {e}", file=sys.stderr)
            seconds = time.perf_counter() - started
            result = check(c, trace, today)
            if trace["answer"] is None:
                result.update(passed=False, problems=["error: no answer"])
            cost = trace["input_tokens"] * PRICE_IN + trace["output_tokens"] * PRICE_OUT
            records.append({"id": c["id"], "group": c["group"], "run": i + 1, "seconds": round(seconds, 2),
                            "cost_usd": round(cost, 5), **result,
                            "tools": trace["tools"], "sources": trace["sources"], "answer": trace["answer"]})
            mark = "PASS" if result["passed"] else "FAIL"
            print(f"[{mark}] {c['id']} run {i + 1}: {'; '.join(result['problems']) or 'ok'}", file=sys.stderr)

    print("\n| Group | Cases | Pass | Tools right | Searched when needed | Right file when searched |")
    print("|---|---|---|---|---|---|")
    for group in dict.fromkeys(r["group"] for r in records):
        rs = [r for r in records if r["group"] == group]
        print(f"| {group} | {len({r['id'] for r in rs})} | {pct([r['passed'] for r in rs])} | "
              f"{pct([r['tools_ok'] for r in rs])} | {pct([r['searched'] for r in rs])} | {pct([r['sources_ok'] for r in rs])} |")
    secs = sorted(r["seconds"] for r in records)
    p95 = secs[min(len(secs) - 1, int(0.95 * len(secs)))]
    print(f"| **All** | {len(cases)} | {pct([r['passed'] for r in records])} | "
          f"{pct([r['tools_ok'] for r in records])} | {pct([r['searched'] for r in records])} | "
          f"{pct([r['sources_ok'] for r in records])} |")
    print(f"\nRuns: {len(records)}  |  latency p50 {statistics.median(secs):.1f}s, p95 {p95:.1f}s  |  "
          f"cost/question ${statistics.mean(r['cost_usd'] for r in records):.4f}  |  "
          f"total ${sum(r['cost_usd'] for r in records):.3f}  |  markdown in {pct([r['markdown'] for r in records])} of answers")

    flaky = [cid for cid in dict.fromkeys(r["id"] for r in records)
             if len({r["passed"] for r in records if r["id"] == cid}) > 1]
    if flaky:
        print(f"Flaky (passed some runs, failed others): {', '.join(flaky)}")

    out = HERE / "results" / f"{datetime.now():%Y%m%d-%H%M}.json"
    out.parent.mkdir(exist_ok=True)
    out.write_text(json.dumps(records, ensure_ascii=False, indent=2))
    print(f"Details: {out.relative_to(HERE.parent)}")


if __name__ == "__main__":
    main()
