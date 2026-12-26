"""Minimal role-based access control for the approval workflow.

Three roles, deliberately simple:
  - "viewer"   : can read proposals and the audit log, cannot decide anything.
  - "reviewer" : can approve or reject a PENDING proposal.
  - "admin"    : everything a reviewer can do, plus read the raw audit log for
                 troubleshooting. Admin is NOT allowed to bypass the approval
                 workflow or edit a past decision - there is deliberately no
                 "force" action anywhere in this codebase. That omission is a
                 design decision, not an oversight: the moment an admin role
                 can silently overrule the audit trail, the audit trail stops
                 proving anything.
"""

from __future__ import annotations

PERMISSIONS = {
    "viewer": {"view_proposal", "view_audit_log"},
    "reviewer": {"view_proposal", "view_audit_log", "approve", "reject"},
    "admin": {"view_proposal", "view_audit_log", "approve", "reject", "view_raw_audit_log"},
}


class PermissionError_(Exception):
    """Named distinctly from the built-in PermissionError so it's unambiguous in logs
    which layer raised it."""


def require_permission(role: str, action: str) -> None:
    allowed = PERMISSIONS.get(role, set())
    if action not in allowed:
        raise PermissionError_(f"role '{role}' is not permitted to '{action}'")
