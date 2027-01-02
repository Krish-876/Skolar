"""Turn a DSA problem sheet (CSV) into SQL that adds it to one student's list.

The CSV has the columns topic,title,url,kind (a header row with those names is
optional); kind is "new" or "revision". The output is one INSERT into
public.dsa_problems (see supabase/migrations/20270107090000_dsa_daily_tasks.sql)
that you run yourself, for example in the Supabase SQL editor. Nothing is sent
anywhere and nothing is written to the repository.

    python backend/scripts/dsa_problems_to_sql.py sheet.csv --user-id <uuid> > import.sql

Rows keep the sheet's order: they are added after the student's last position.
A url already in the student's list is left as it is, except that an imported
revision not planned yet becomes new when the sheet lists it as new.

Duplicate urls in the sheet are removed by the database's rule (url_key below,
the same as public.dsa_url_key): the first row wins, but a "new" row wins over
"revision" rows, keeping its own place. Each removed row is printed to stderr.
"""

from __future__ import annotations

import argparse
import csv
import re
import sys
import uuid
from dataclasses import dataclass
from pathlib import Path
from typing import Iterable, TextIO

COLUMNS = ("topic", "title", "url", "kind")
KINDS = ("new", "revision")
MAX_TOPIC = 120
MAX_TITLE = 200
MAX_URL = 2000

_LEETCODE = re.compile(r"^https?://(?:www\.)?leetcode\.com/problems/([^/?#]+)", re.IGNORECASE)
_URL_OK = re.compile(r"^https?://[^/?#\s]+", re.IGNORECASE)


def url_key(url: str) -> str:
    """The normalised url, exactly as public.dsa_url_key computes it.

    LeetCode problem pages become https://leetcode.com/problems/<slug>. Other
    urls lose only their fragment, their utm_* query parameters and trailing
    slashes: the rest of the query can identify the page.
    """
    v = url.strip().split("#", 1)[0]
    match = _LEETCODE.match(v)
    if match:
        return "https://leetcode.com/problems/" + match.group(1).lower()
    base, _, query = v.partition("?")
    kept = [p for p in query.split("&") if p and not p.split("=", 1)[0].lower().startswith("utm_")]
    return base.rstrip("/") + ("?" + "&".join(kept) if kept else "")


@dataclass(frozen=True)
class Problem:
    line: int
    topic: str
    title: str
    url: str
    kind: str


@dataclass(frozen=True)
class Duplicate:
    removed: Problem
    kept: Problem


class SheetError(ValueError):
    pass


def read_sheet(rows: Iterable[list[str]]) -> list[Problem]:
    """Parse CSV rows; blank rows are skipped, a header row is optional."""
    problems: list[Problem] = []
    first = True
    for line, row in enumerate(rows, start=1):
        cells = [c.strip() for c in row]
        if not any(cells):
            continue
        # The header may follow blank rows: it is the first nonblank one.
        is_header = first and [c.lower() for c in cells] == list(COLUMNS)
        first = False
        if is_header:
            continue
        if len(cells) != len(COLUMNS):
            raise SheetError(f"line {line}: expected 4 columns (topic,title,url,kind), got {len(cells)}")
        topic, title, url, kind = cells
        kind = kind.lower()
        if not topic or len(topic) > MAX_TOPIC:
            raise SheetError(f"line {line}: topic must be 1 to {MAX_TOPIC} characters")
        if not title or len(title) > MAX_TITLE:
            raise SheetError(f"line {line}: title must be 1 to {MAX_TITLE} characters")
        if not _URL_OK.match(url) or len(url) > MAX_URL:
            raise SheetError(f"line {line}: url must start with http:// or https:// (got {url!r})")
        if kind not in KINDS:
            raise SheetError(f"line {line}: kind must be new or revision (got {kind!r})")
        if any("\x00" in c for c in cells):
            raise SheetError(f"line {line}: contains a NUL character")
        problems.append(Problem(line, topic, title, url, kind))
    return problems


def dedupe(problems: list[Problem]) -> tuple[list[Problem], list[Duplicate]]:
    """One row per url_key, in sheet order. The first row wins unless a later
    duplicate is "new" and the kept one is "revision": a url in both lists is
    kept as new, at the new row's place."""
    kept: dict[str, Problem] = {}
    removed: list[Duplicate] = []
    for p in problems:
        key = url_key(p.url)
        first = kept.get(key)
        if first is None:
            kept[key] = p
        elif first.kind == "revision" and p.kind == "new":
            kept[key] = p
            removed.append(Duplicate(removed=first, kept=p))
        else:
            removed.append(Duplicate(removed=p, kept=first))
    return sorted(kept.values(), key=lambda p: p.line), removed


def _literal(text: str) -> str:
    return "'" + text.replace("'", "''") + "'"


def to_sql(problems: list[Problem], user_id: str) -> str:
    uid = str(uuid.UUID(user_id))
    if not problems:
        return "-- The sheet has no problems: nothing to import.\n"
    values = ",\n".join(
        f"    ({n}, {_literal(p.topic)}, {_literal(p.title)}, {_literal(p.url)}, {_literal(p.kind)})"
        for n, p in enumerate(problems, start=1)
    )
    return f"""-- DSA problem list import: {len(problems)} problems for student {uid}.
-- Generated by backend/scripts/dsa_problems_to_sql.py. Run it once; running it
-- again adds nothing that is already there.
BEGIN;
WITH base AS (
    SELECT COALESCE(max(position), 0) AS last FROM public.dsa_problems WHERE user_id = '{uid}'
)
INSERT INTO public.dsa_problems (user_id, position, topic, title, url, kind)
SELECT '{uid}', base.last + v.n, v.topic, v.title, v.url, v.kind
  FROM base, (VALUES
{values}
  ) AS v(n, topic, title, url, kind)
ON CONFLICT (user_id, url_key) DO UPDATE SET kind = 'new'
 WHERE dsa_problems.kind = 'revision' AND EXCLUDED.kind = 'new' AND dsa_problems.status = 'todo';
COMMIT;
"""  # noqa: S608 - written to a file the student runs by hand, never executed here; uid is a parsed UUID and every text value goes through _literal


def report(duplicates: list[Duplicate], out: TextIO) -> None:
    for d in duplicates:
        print(
            f"removed duplicate: line {d.removed.line} ({d.removed.kind}) {d.removed.url}"
            f" -- kept line {d.kept.line} ({d.kept.kind})",
            file=out,
        )
    print(f"{len(duplicates)} duplicate(s) removed", file=out)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n", 1)[0])
    parser.add_argument("csv", type=Path, help="the sheet, columns topic,title,url,kind")
    parser.add_argument("--user-id", required=True, help="the student's users.id (uuid)")
    parser.add_argument("-o", "--output", type=Path, help="write the SQL here instead of stdout")
    args = parser.parse_args(argv)
    try:
        uuid.UUID(args.user_id)
    except ValueError:
        parser.error("--user-id must be a uuid")

    try:
        with args.csv.open(newline="", encoding="utf-8-sig") as f:
            problems = read_sheet(csv.reader(f))
    except SheetError as e:
        print(f"{args.csv}: {e}", file=sys.stderr)
        return 1

    unique, duplicates = dedupe(problems)
    report(duplicates, sys.stderr)
    sql = to_sql(unique, args.user_id)
    if args.output:
        args.output.write_text(sql, encoding="utf-8", newline="\n")
        print(f"{len(unique)} problems written to {args.output}", file=sys.stderr)
    else:
        sys.stdout.write(sql)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
