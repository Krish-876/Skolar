"""A small in-memory stand-in for the supabase-py query builder, for Nova chat-history tests.

Supports what chat_history_service, sessions and proposals_service use: select / insert (one row or
a list) / update / delete, eq / lt / in_ / is_ / not_.is_, order (several keys) / limit, and rpc
through registered handlers. Rows are plain dicts; ``fail`` makes a table raise.
"""

from __future__ import annotations

import uuid
from datetime import datetime, timedelta, timezone
from typing import Any


# Column defaults of the real tables, where the code relies on them.
DEFAULTS: dict[str, dict[str, Any]] = {
    "nova_unconfirmed_proposals": {"status": "pending", "resolved_at": None, "resulting_row_id": None},
}


class _Result:
    def __init__(self, data):
        self.data = data


class _Not:
    def __init__(self, q: "_Query"):
        self.q = q

    def is_(self, col, val):
        self.q.filters.append(lambda r: r.get(col) is not None)
        return self.q


class _Query:
    def __init__(self, table: "_Table", op: str, payload: Any = None):
        self.table, self.op, self.payload = table, op, payload
        self.filters: list = []
        self.orders: list[tuple[str, bool]] = []
        self.limit_n: int | None = None
        self.not_ = _Not(self)

    def select(self, *_a, **_k):
        return self

    def eq(self, col, val):
        self.filters.append(lambda r: r.get(col) == val)
        return self

    def lt(self, col, val):
        self.filters.append(lambda r: r.get(col) is not None and str(r.get(col)) < str(val))
        return self

    def in_(self, col, vals):
        vals = list(vals)
        self.filters.append(lambda r: r.get(col) in vals)
        return self

    def is_(self, col, val):
        self.filters.append(lambda r: r.get(col) is None)
        return self

    def order(self, col, desc=False):
        self.orders.append((col, desc))
        return self

    def limit(self, n):
        self.limit_n = n
        return self

    def _match(self):
        rows = [r for r in self.table.rows if all(f(r) for f in self.filters)]
        for col, desc in reversed(self.orders):
            rows.sort(key=lambda r: (r.get(col) is None, r.get(col) if r.get(col) is not None else ""), reverse=desc)
        if self.limit_n is not None:
            rows = rows[: self.limit_n]
        return rows

    def execute(self):
        db = self.table.db
        db.calls.append((self.table.name, self.op))
        if self.table.name in db.fail:
            raise db.fail[self.table.name]
        if self.op == "insert":
            items = self.payload if isinstance(self.payload, list) else [self.payload]
            new = []
            now = db.tick()
            for item in items:
                row = {**DEFAULTS.get(self.table.name, {}), **item}
                row.setdefault("id", str(uuid.uuid4()))
                row.setdefault("created_at", now)
                new.append(row)
            for hook in db.insert_hooks.get(self.table.name, []):
                hook(new)
            self.table.rows.extend(new)
            return _Result([dict(r) for r in new])
        if self.op == "update":
            rows = self._match()
            for r in rows:
                r.update(self.payload)
            return _Result([dict(r) for r in rows])
        if self.op == "delete":
            rows = self._match()
            self.table.rows[:] = [r for r in self.table.rows if r not in rows]
            return _Result([dict(r) for r in rows])
        return _Result([dict(r) for r in self._match()])


class _Table:
    def __init__(self, db: "FakeDB", name: str):
        self.db, self.name, self.rows = db, name, []

    def select(self, *_a, **_k):
        return _Query(self, "select")

    def insert(self, payload):
        return _Query(self, "insert", payload)

    def update(self, payload):
        return _Query(self, "update", payload)

    def delete(self):
        return _Query(self, "delete")


class _Rpc:
    def __init__(self, db, name, params):
        self.db, self.name, self.params = db, name, params

    def execute(self):
        self.db.calls.append((self.name, "rpc"))
        if self.name in self.db.fail:
            raise self.db.fail[self.name]
        return _Result(self.db.rpcs[self.name](self.db, self.params))


class FakeDB:
    def __init__(self):
        self.tables: dict[str, _Table] = {}
        self.fail: dict[str, Exception] = {}
        self.rpcs: dict[str, Any] = {}
        self.insert_hooks: dict[str, list] = {}
        self.calls: list[tuple[str, str]] = []
        self._t = datetime(2026, 12, 24, 10, 0, tzinfo=timezone.utc)

    def tick(self) -> str:
        """A strictly increasing created_at, like now() in separate statements."""
        self._t += timedelta(seconds=1)
        return self._t.isoformat()

    def table(self, name: str) -> _Table:
        return self.tables.setdefault(name, _Table(self, name))

    def rpc(self, name, params):
        return _Rpc(self, name, params)

    def rows(self, name: str) -> list[dict]:
        return self.table(name).rows
