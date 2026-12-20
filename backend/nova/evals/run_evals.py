"""Run Nova eval scenarios through the real ask_nova and score the replies.

Usage (from backend/):
    python -m nova.evals.run_evals
    python -m nova.evals.run_evals --only exam5d-weak-what-now
    python -m nova.evals.run_evals --no-judge --out results.json

Exit code is non-zero if any mechanical rule fails or any scenario errors.
Judge criteria are advisory: they are reported but never affect the exit code.
"""

from __future__ import annotations

import argparse
import json
import logging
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


def reply_to_dict(parsed: Any) -> dict[str, Any]:
    """Flatten ask_nova's ParsedChatResponse into the plain dict the scorer reads."""
    resp = parsed.response
    return {
        "type": resp.type,
        "message": resp.message,
        "data": resp.data,
        "suggestions": list(resp.suggestions),
        "proposed_facts": [f.model_dump() for f in parsed.raw_proposed_facts],
    }


def judge_reply(
    client: Any, model: str, scenario: dict[str, Any], reply: dict[str, Any], criteria: list[str]
) -> list[RuleResult]:
    """Ask an LLM to grade `reply` against plain-English criteria."""
    user_payload = {
        "student_context": scenario["snapshot"],
        "chat_history": scenario["history"],
        "student_message": scenario["message"],
        "nova_reply": {"message": reply["message"], "data": reply["data"], "suggestions": reply["suggestions"]},
        "criteria": criteria,
    }
    try:
        resp = client.chat.completions.create(
            model=model,
            messages=[
                {"role": "system", "content": JUDGE_SYSTEM_PROMPT},
                {"role": "user", "content": json.dumps(user_payload, default=str)},
            ],
            temperature=0,
            response_format={"type": "json_object"},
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
        parsed = ask_nova(
            groq,
            scenario["snapshot"],
            scenario["message"],
            [ChatTurn(**t) for t in scenario["history"]],
            groq_backup=groq_backup,
            model=model,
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


def to_jsonable(results: list[dict[str, Any]]) -> list[dict[str, Any]]:
    return [
        {
            "id": r["id"],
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
        choices=("default", "advisor"),
        default="default",
        help="scenario suite to run; 'advisor' runs only the advisor-persona scenarios "
        "(set NOVA_ADVISOR_PROMPT=true so the addendum is actually applied)",
    )
    parser.add_argument("--no-judge", action="store_true", help="skip the LLM judge criteria")
    parser.add_argument("--out", metavar="FILE", help="write full results (replies and rule outcomes) as JSON")
    parser.add_argument("--delay", type=float, default=0.0, help="seconds to sleep between scenarios (rate limits)")
    args = parser.parse_args(argv)

    pool = SCENARIOS
    if args.suite == "advisor":
        from nova.evals.scenarios_advisor import ADVISOR_SCENARIOS

        pool = ADVISOR_SCENARIOS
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

    results = []
    for i, scenario in enumerate(scenarios):
        if i and args.delay:
            time.sleep(args.delay)
        results.append(run_scenario(scenario, groq, groq_backup, GROQ_MODEL, judge=not args.no_judge))

    print_table(results)
    if args.out:
        with open(args.out, "w", encoding="utf-8") as fh:
            json.dump(to_jsonable(results), fh, indent=2, default=str)
        print(f"Wrote {args.out}")
    return 1 if has_mechanical_failure(results) else 0


if __name__ == "__main__":
    sys.exit(main())
