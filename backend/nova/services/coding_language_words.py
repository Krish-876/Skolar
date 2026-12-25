"""The coding language a student names in their own words, matched by code, never guessed.

:func:`language_from_words` returns 'cpp', 'java', 'python' or 'other' only when, after leaving
out every language the student rejects, the words name exactly one.  Rejected means a cue such as
"not", "don't know", "don't want", "instead of", "rather than" or "switch from" stands before it in
the same clause ("I know Java, not C++" -> java; "I don't know Java" -> None).  A language joined
to a rejected one by "or", "and" or "nor" is rejected with it ("I don't know Java or Python").

None also when two languages remain, or when the only one left is plain "C": C is not one of the
four, and "C" may mean C or C++.  :func:`language_needs_question` says when Nova should then ask
which of C++, Java, Python or another language the student wants to use.

'other' is a language on the list below that is not C++, Java or Python.  Anything else (a
language not on the list, "coding", "DSA") is not a language here.
"""

from __future__ import annotations

import re
from dataclasses import dataclass
from typing import Any

PLAIN_C = "c"

_PATTERNS: tuple[tuple[str, re.Pattern[str]], ...] = (
    ("cpp", re.compile(r"(?<![\w+#])(?:c\s*\+\+|cpp|c\s*plus\s*plus)(?![\w+#])")),
    ("java", re.compile(r"(?<!\w)java(?!\w|\s*script)")),
    ("python", re.compile(r"(?<!\w)python(?:\s*3)?(?!\w)")),
    ("other", re.compile(
        r"(?<!\w)(?:javascript|typescript|golang|rust|kotlin|ruby|php|scala|swift|c\s*#|c\s*sharp|csharp)(?![\w#])"
    )),
    # Plain "C", only where it reads as a language: "I know C", "in C", "C programming".
    (PLAIN_C, re.compile(
        r"(?:\b(?:in|know|knew|use|using|code|coding|learn|learnt|learned|learning|write|writing|with|only|just|"
        r"program|programming|prefer|like|love|do|did)\s+)(c)(?![\w+#.\-]|\s*(?:plus|sharp|\+|#))"
        r"|(?<![\w+#.])(c)(?=\s+(?:language|programming|lang|code)\b)"
    )),
)

# A clause ends at punctuation or a joining word; a cue only rejects within its clause.
_BOUNDARY = re.compile(r"[,.;:!?\n()]|\b(?:but|because|so|though|although|however|whereas|while|then)\b")
_REJECT = re.compile(
    r"\b(?:not|no|never|nor|without|except|instead\s+of|rather\s+than|than|other\s+than|apart\s+from|"
    r"hate|avoid|quit|leave|leaving|switch(?:ing)?\s+from|move\s+away\s+from|moving\s+away\s+from|"
    r"dont|doesnt|didnt|cant|cannot|wont|isnt|arent|havent|hardly|barely)\b|n't\b"
)
_JOINED = re.compile(r"^\s*,?\s*(?:or|and|nor|/|&)\s*$")
_FIRST_PERSON = re.compile(r"\b(?:i|i'm|im|i've|ive|i'd|my|me|we)\b")


@dataclass(frozen=True)
class Mention:
    language: str  # cpp | java | python | other | c (plain C)
    start: int
    end: int
    rejected: bool


def _normalise(words: str) -> str:
    return words.lower().replace("\u2019", "'").replace("\u2018", "'")


def mentions(words: Any) -> list[Mention]:
    """Every language named, in order, each marked rejected or not."""
    if not isinstance(words, str) or not words.strip():
        return []
    text = _normalise(words)
    found: list[tuple[int, int, str]] = []
    for language, pattern in _PATTERNS:
        for m in pattern.finditer(text):
            group = next((g for g in range(1, (pattern.groups or 0) + 1) if m.group(g) is not None), 0)
            found.append((m.start(group), m.end(group), language))
    found.sort()
    out: list[Mention] = []
    for start, end, language in found:
        if out and start < out[-1].end:  # overlapping matches: keep the first
            continue
        prev_end = out[-1].end if out else 0
        between = text[prev_end:start]
        if out and _JOINED.match(between):
            rejected = out[-1].rejected
        else:
            cut = 0
            for b in _BOUNDARY.finditer(between):
                cut = b.end()
            rejected = bool(_REJECT.search(between[cut:]))
        out.append(Mention(language, start, end, rejected))
    return out


def _kept(words: Any) -> set[str]:
    return {m.language for m in mentions(words) if not m.rejected}


def language_from_words(words: Any) -> str | None:
    kept = _kept(words)
    if len(kept) != 1 or PLAIN_C in kept:
        return None
    return kept.pop()


def language_needs_question(words: Any) -> bool:
    """The student speaks about themselves and leaves two languages, or only plain C: save nothing
    and ask which of C++, Java, Python or another language they want to use."""
    if not isinstance(words, str) or not _FIRST_PERSON.search(_normalise(words)):
        return False
    kept = _kept(words)
    return len(kept) >= 2 or kept == {PLAIN_C}
