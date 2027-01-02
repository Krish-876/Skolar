"""Run Nova eval scenarios through the real ask_nova and score the replies.

Usage (from backend/):
    python -m nova.evals.run_evals
    python -m nova.evals.run_evals --only exam5d-weak-what-now
    python -m nova.evals.run_evals --no-judge --out results.json
    python -m nova.evals.run_evals --repeat 3 --pause 15

Exit code is non-zero if any mechanical rule fails or any scenario errors.
Judge criteria are advisory: they are reported but never affect the exit code.
"""

from __future__ import annotations

import argparse
import json
import logging
import math
import re
import sys
import time
from typing import Any

from nova.evals.scenarios import SCENARIOS
from nova.evals.scoring import JUDGE_KEY, RuleResult, score_mechanical

logger = logging.getLogger(__name__)

JUDGE_SYSTEM_PROMPT = (
    "You are a strict evaluator of an AI study mentor called Nova. You are given the student's context, the "
    "student's message, Nova's reply, and a list of criteria. For each criterion decide if the reply satisfies it. "
    'Output only JSON: {"results": [{"criterion": "<verbatim>", "pass": true|false, "reason": "<one sentence>"}]} '
    "with exactly one entry per criterion, in the same order."
)


MAX_RATE_LIMIT_RETRIES = 4
_RETRY_IN = re.compile(r"try again in\s+(?:(\d+)m)?\s*([\d.]+)s", re.IGNORECASE)


def _is_rate_limit(exc: BaseException) -> bool:
    return type(exc).__name__ == "RateLimitError" or getattr(exc, "status_code", None) == 429


def _retry_wait_seconds(exc: BaseException) -> int:
    """Seconds to sleep before retrying: the N in "try again in Ns" plus 1 (60s if unparseable)."""
    m = _RETRY_IN.search(str(exc))
    if not m:
        return 61
    return math.ceil(int(m.group(1) or 0) * 60 + float(m.group(2))) + 1


def with_rate_limit_retry(fn: Any) -> Any:
    """Call fn(); on a 429 sleep as the error asks and retry, up to MAX_RATE_LIMIT_RETRIES times."""
    for attempt in range(MAX_RATE_LIMIT_RETRIES + 1):
        try:
            return fn()
        except Exception as e:
            if not _is_rate_limit(e) or attempt == MAX_RATE_LIMIT_RETRIES:
                raise
            wait = _retry_wait_seconds(e)
            print(f"  rate limited, sleeping {wait}s (retry {attempt + 1}/{MAX_RATE_LIMIT_RETRIES})", flush=True)
            time.sleep(wait)


def reply_to_dict(parsed: Any) -> dict[str, Any]:
    """Flatten ask_nova's ParsedChatResponse into the plain dict the scorer reads."""
    resp = parsed.response
    return {
        "type": resp.type,
        "message": resp.message,
        "data": resp.data,
        "suggestions": list(resp.suggestions),
        "open": resp.open,
        "proposed_facts": [f.model_dump() for f in parsed.raw_proposed_facts],
    }


def judge_reply(
    client: Any, model: str, scenario: dict[str, Any], reply: dict[str, Any], criteria: list[str]
) -> list[RuleResult]:
    """Ask an LLM to grade `reply` against plain-English criteria."""
    user_payload = {
        "student_context": scenario["snapshot"],
        "chat_history": [
            *([{"role": "assistant", "content": scenario["opening"]}] if scenario.get("opening") else []),
            *scenario["history"],
        ],
        "student_message": scenario["message"],
        "nova_reply": {"message": reply["message"], "data": reply["data"], "suggestions": reply["suggestions"]},
        "criteria": criteria,
    }
    try:
        resp = with_rate_limit_retry(
            lambda: client.chat.completions.create(
                model=model,
                messages=[
                    {"role": "system", "content": JUDGE_SYSTEM_PROMPT},
                    {"role": "user", "content": json.dumps(user_payload, default=str)},
                ],
                temperature=0,
                response_format={"type": "json_object"},
            )
        )
        graded = json.loads(resp.choices[0].message.content or "{}").get("results", [])
        results = []
        for i, criterion in enumerate(criteria):
            entry = graded[i] if i < len(graded) and isinstance(graded[i], dict) else {}
            results.append(
                RuleResult(
                    f"judge: {criterion}", bool(entry.get("pass")), str(entry.get("reason", "no verdict")), "judge"
                )
            )
        return results
    except Exception as e:  # judge trouble must never look like a Nova failure
        logger.warning("judge call failed: %s", e)
        return [RuleResult(f"judge: {c}", False, f"judge error: {e}", "judge") for c in criteria]


def run_scenario(scenario: dict[str, Any], groq: Any, groq_backup: Any, model: str, judge: bool) -> dict[str, Any]:
    from nova.schemas.chat import ChatTurn
    from nova.services.chat_service import ask_nova

    out: dict[str, Any] = {"id": scenario["id"], "error": None, "reply": None, "rules": []}
    try:
        parsed = with_rate_limit_retry(
            lambda: ask_nova(
                groq,
                scenario["snapshot"],
                scenario["message"],
                [ChatTurn(**t) for t in scenario["history"]],
                groq_backup=groq_backup,
                model=model,
                opening=scenario.get("opening"),
            )
        )
        reply = reply_to_dict(parsed)
    except Exception as e:
        out["error"] = f"{type(e).__name__}: {e}"
        return out

    out["reply"] = reply
    expect = scenario["expect"]
    out["rules"] = score_mechanical(expect, reply)
    criteria = expect.get(JUDGE_KEY)
    if judge and criteria:
        out["rules"] += judge_reply(groq, model, scenario, reply, criteria)
    return out


def _summarise(result: dict[str, Any]) -> tuple[int, int, int, int]:
    mech = [r for r in result["rules"] if r.kind == "mechanical"]
    judged = [r for r in result["rules"] if r.kind == "judge"]
    return (
        sum(r.passed for r in mech),
        len(mech),
        sum(r.passed for r in judged),
        len(judged),
    )


def print_table(results: list[dict[str, Any]]) -> None:
    width = max(len(r["id"]) for r in results) if results else 10
    print(f"{'scenario'.ljust(width)}  mech   judge  rules")
    print("-" * (width + 40))
    for r in results:
        if r["error"]:
            print(f"{r['id'].ljust(width)}  ERROR  -      {r['error']}")
            continue
        mp, mt, jp, jt = _summarise(r)
        marks = " ".join(
            f"{x.rule.split(':')[0]}={'ok' if x.passed else 'FAIL'}" for x in r["rules"] if x.kind == "mechanical"
        )
        judge_cell = f"{jp}/{jt}" if jt else "-"
        print(f"{r['id'].ljust(width)}  {mp}/{mt}".ljust(width + 9) + f"  {judge_cell.ljust(5)}  {marks}")
    print("-" * (width + 40))

    failures = [(r["id"], x) for r in results for x in r["rules"] if not x.passed]
    for sid, rule in failures:
        print(f"  [{rule.kind}] {sid}: {rule.rule} -> {rule.detail}")

    all_rules = [x for r in results for x in r["rules"]]
    mech = [x for x in all_rules if x.kind == "mechanical"]
    judged = [x for x in all_rules if x.kind == "judge"]
    errors = sum(1 for r in results if r["error"])
    print(f"\nMechanical: {sum(x.passed for x in mech)}/{len(mech)}")
    if judged:
        print(f"Judge:      {sum(x.passed for x in judged)}/{len(judged)}")
    total = len(all_rules)
    print(
        f"Total score: {sum(x.passed for x in all_rules)}/{total}"
        + (f"  ({errors} scenario error(s))" if errors else "")
    )


def has_mechanical_failure(results: list[dict[str, Any]]) -> bool:
    return any(r["error"] or any(x.kind == "mechanical" and not x.passed for x in r["rules"]) for r in results)


def progress_line(index: int, total: int, result: dict[str, Any], run: int, repeat: int) -> str:
    tag = f"[{index}/{total}] {result['id']}" + (f" (run {run}/{repeat})" if repeat > 1 else "")
    if result["error"]:
        return f"{tag}: ERROR {result['error']}"
    mp, mt, jp, jt = _summarise(result)
    return f"{tag}: mech {mp}/{mt}" + (f", judge {jp}/{jt}" if jt else "")


def print_repeat_summary(runs: dict[str, list[dict[str, Any]]]) -> None:
    """Pass rate per scenario and per rule across repeated runs."""
    width = max((len(i) for i in runs), default=10)
    print(f"{'scenario'.ljust(width)}  clean runs  rule pass rates")
    print("-" * (width + 50))
    total_rules = passed_rules = 0
    for sid, results in runs.items():
        n = len(results)
        clean = sum(
            1 for r in results if not r["error"] and all(x.passed for x in r["rules"] if x.kind == "mechanical")
        )
        rates: dict[str, list[bool]] = {}
        for r in results:
            for x in r["rules"]:
                rates.setdefault(x.rule, []).append(x.passed)
                total_rules += 1
                passed_rules += x.passed
        errors = sum(1 for r in results if r["error"])
        cells = " ".join(f"{k.split(':')[0]}={sum(v)}/{n}" for k, v in rates.items())
        print(
            f"{sid.ljust(width)}  {clean}/{n}".ljust(width + 14)
            + f"  {cells}"
            + (f"  ({errors} error(s))" if errors else "")
        )
    print("-" * (width + 50))
    pct = f"{100 * passed_rules / total_rules:.0f}%" if total_rules else "n/a"
    print(f"Overall rule pass rate: {passed_rules}/{total_rules} ({pct})")


def to_jsonable(results: list[dict[str, Any]]) -> list[dict[str, Any]]:
    return [
        {
            "id": r["id"],
            "run": r.get("run", 1),
            "error": r["error"],
            "reply": r["reply"],
            "rules": [{"rule": x.rule, "kind": x.kind, "passed": x.passed, "detail": x.detail} for x in r["rules"]],
        }
        for r in results
    ]


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Score Nova's chat replies against fixed scenarios.")
    parser.add_argument("--only", metavar="ID", help="run just this scenario id")
    parser.add_argument(
        "--suite",
        choices=("default", "advisor", "placement"),
        default="default",
        help="scenario suite to run; 'advisor' runs only the advisor-persona scenarios "
        "(set NOVA_ADVISOR_PROMPT=true so the addendum is actually applied); 'placement' runs the scenarios "
        "on getting to know a student and saying where they stand",
    )
    parser.add_argument("--no-judge", action="store_true", help="skip the LLM judge criteria")
    parser.add_argument("--out", metavar="FILE", help="write full results (replies and rule outcomes) as JSON")
    parser.add_argument(
        "--pause",
        "--delay",
        dest="pause",
        type=float,
        default=10.0,
        help="seconds to sleep between scenario runs, to stay under rate limits (default 10)",
    )
    parser.add_argument(
        "--repeat", type=int, default=1, metavar="N", help="run each scenario N times, report pass rate"
    )
    args = parser.parse_args(argv)
    if args.repeat < 1:
        parser.error("--repeat must be at least 1")

    pool = SCENARIOS
    if args.suite == "advisor":
        from nova.evals.scenarios_advisor import ADVISOR_SCENARIOS

        pool = ADVISOR_SCENARIOS
    elif args.suite == "placement":
        from nova.evals.scenarios_placement import PLACEMENT_SCENARIOS

        pool = PLACEMENT_SCENARIOS
    scenarios = pool
    if args.only:
        scenarios = [s for s in pool if s["id"] == args.only]
        if not scenarios:
            print(f"No scenario with id {args.only!r}. Known ids:", file=sys.stderr)
            print("\n".join(f"  {s['id']}" for s in pool), file=sys.stderr)
            return 2

    # Same client setup the app uses; no key handling duplicated here.
    from nova.services.chat_service import GROQ_MODEL
    from nova.services.clients import get_clients

    _, groq, groq_backup = get_clients()

    from nova.services.chat_service import advisor_prompt_enabled

    print(f"NOVA_ADVISOR_PROMPT: {'on' if advisor_prompt_enabled() else 'off'}  (suite: {args.suite})\n", flush=True)

    results: list[dict[str, Any]] = []
    by_scenario: dict[str, list[dict[str, Any]]] = {}
    total = len(scenarios)
    first = True
    for i, scenario in enumerate(scenarios, 1):
        for run in range(1, args.repeat + 1):
            if not first and args.pause:
                time.sleep(args.pause)
            first = False
            result = run_scenario(scenario, groq, groq_backup, GROQ_MODEL, judge=not args.no_judge)
            result["run"] = run
            results.append(result)
            by_scenario.setdefault(scenario["id"], []).append(result)
            print(progress_line(i, total, result, run, args.repeat), flush=True)

    print()
    if args.repeat > 1:
        print_repeat_summary(by_scenario)
    else:
        print_table(results)
    if args.out:
        with open(args.out, "w", encoding="utf-8") as fh:
            json.dump(to_jsonable(results), fh, indent=2, default=str)
        print(f"Wrote {args.out}")
    return 1 if has_mechanical_failure(results) else 0


if __name__ == "__main__":
    sys.exit(main())
