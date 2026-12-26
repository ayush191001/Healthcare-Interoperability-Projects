"""Append-only, tamper-evident audit log.

WHY HASH-CHAINED: "we log everything" is a weak security claim if the log itself can be
silently edited afterward - anyone with file access could remove the entry that proves
something went wrong. A hash chain (each entry stores a hash of itself AND the previous
entry's hash) makes that detectable: change or delete any entry, and every hash after it
stops matching, which verify_integrity() below catches. This is the same core idea behind
blockchains and tamper-evident logging systems generally, implemented here at the smallest
scale that still teaches it for real - not a toy that only pretends to check.

Storage is one JSON object per line (JSONL) in an append-only file - deliberately NOT a
database table yet. The concept (hash-chained, append-only, role-gated writes) is identical
whether the backing store is a flat file or an IRIS persistent class; moving this onto IRIS
later is a storage-layer swap, not a redesign.
"""

from __future__ import annotations

import hashlib
import json
import os
import time
from dataclasses import dataclass, asdict


GENESIS_HASH = "0" * 64  # the hash "before" the first entry - an arbitrary, documented constant


@dataclass
class AuditEntry:
    index: int
    timestamp: float
    actor: str          # who/what performed the action, e.g. "ai_mapping_agent" or "reviewer:priya"
    action: str          # e.g. "propose_mapping", "approve", "reject", "access_denied"
    resource: str        # what the action was performed on, e.g. a mapping proposal's id
    details: dict
    prev_hash: str
    entry_hash: str = ""  # computed in __post_init__-equivalent, set by the log, not the caller


def _compute_hash(index: int, timestamp: float, actor: str, action: str,
                   resource: str, details: dict, prev_hash: str) -> str:
    """Hash everything about the entry EXCEPT its own hash, chained to the previous entry's
    hash. Using a canonical (sorted-keys) JSON encoding so the same logical entry always
    hashes identically, regardless of dict ordering."""
    payload = json.dumps(
        {"index": index, "timestamp": timestamp, "actor": actor, "action": action,
         "resource": resource, "details": details, "prev_hash": prev_hash},
        sort_keys=True,
    )
    return hashlib.sha256(payload.encode("utf-8")).hexdigest()


class AuditLog:
    def __init__(self, path: str):
        self.path = path
        if not os.path.exists(path):
            open(path, "w", encoding="utf-8").close()

    def _read_all(self) -> list[AuditEntry]:
        entries = []
        with open(self.path, "r", encoding="utf-8") as fh:
            for line in fh:
                line = line.strip()
                if line:
                    entries.append(AuditEntry(**json.loads(line)))
        return entries

    def record(self, actor: str, action: str, resource: str, details: dict | None = None) -> AuditEntry:
        """Append one entry. This is the ONLY way entries get written - there is no update
        or delete method, by design. An append-only log that can't be edited is what makes
        the integrity check below meaningful rather than theater."""
        existing = self._read_all()
        index = len(existing)
        prev_hash = existing[-1].entry_hash if existing else GENESIS_HASH
        timestamp = time.time()
        details = details or {}
        entry_hash = _compute_hash(index, timestamp, actor, action, resource, details, prev_hash)
        entry = AuditEntry(index=index, timestamp=timestamp, actor=actor, action=action,
                            resource=resource, details=details, prev_hash=prev_hash,
                            entry_hash=entry_hash)
        with open(self.path, "a", encoding="utf-8") as fh:
            fh.write(json.dumps(asdict(entry)) + "\n")
        return entry

    def verify_integrity(self) -> tuple[bool, int | None]:
        """Walk the whole chain and recompute every hash. Returns (True, None) if intact,
        or (False, index) naming the first entry where the chain breaks - which could mean
        that entry was edited, an earlier entry was edited (changing what it should chain
        from), or an entry was deleted (shifting every index after it)."""
        entries = self._read_all()
        expected_prev = GENESIS_HASH
        for entry in entries:
            if entry.prev_hash != expected_prev:
                return False, entry.index
            recomputed = _compute_hash(entry.index, entry.timestamp, entry.actor, entry.action,
                                        entry.resource, entry.details, entry.prev_hash)
            if recomputed != entry.entry_hash:
                return False, entry.index
            expected_prev = entry.entry_hash
        return True, None

    def all_entries(self) -> list[AuditEntry]:
        return self._read_all()
