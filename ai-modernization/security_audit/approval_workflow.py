"""Approval workflow — ties the Mapping Agent's flagged proposals to access control and
the audit log, reusing the exact safety pattern IHIP already proved out:
IntegrationRecommendation's PENDING/APPROVED/REJECTED lifecycle, where a decision can only
be made once and only by someone with the right role. Nothing here invents a new safety
model - it's the same one, because that pattern already does the one job that matters:
the AI agent proposes, a human decides, and nothing is silently overwritten.

Run it with:
    cd ai-modernization/security_audit
    python approval_workflow.py
"""

from __future__ import annotations

import os
import sys
import uuid

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "mapping_agent"))
from mapping_agent import build_proposal  # noqa: E402

from access_control import require_permission, PermissionError_
from audit_log import AuditLog


class ApprovalWorkflow:
    def __init__(self, audit_log: AuditLog):
        self.audit_log = audit_log
        self.proposals: dict[str, dict] = {}  # id -> {status, field_mapping, ...}

    def submit_proposal(self, field_mapping: dict, source_message: str) -> str:
        """The AI agent submits one flagged field mapping for human review. Status starts
        PENDING - there is no code path anywhere in this class that lets a proposal start
        as APPROVED."""
        proposal_id = str(uuid.uuid4())[:8]
        self.proposals[proposal_id] = {
            "status": "PENDING",
            "field_mapping": field_mapping,
            "source_message": source_message,
        }
        self.audit_log.record(
            actor="ai_mapping_agent", action="propose_mapping", resource=proposal_id,
            details={"hl7_location": field_mapping["hl7_location"],
                     "source_message": source_message, "confidence": field_mapping["confidence"]},
        )
        return proposal_id

    def decide(self, proposal_id: str, decision: str, actor: str, role: str, reason: str = "") -> None:
        """decision is 'approve' or 'reject'. Every call is permission-checked AND
        state-checked (refuses to touch anything not currently PENDING) before it's allowed
        to log or mutate anything - mirroring IntegrationRecommendation.RecordDecision()'s
        two safety guards in the IHIP project exactly."""
        if decision not in ("approve", "reject"):
            raise ValueError("decision must be 'approve' or 'reject'")

        try:
            require_permission(role, decision)
        except PermissionError_ as e:
            self.audit_log.record(actor=actor, action="access_denied", resource=proposal_id,
                                   details={"attempted": decision, "role": role, "reason": str(e)})
            raise

        proposal = self.proposals.get(proposal_id)
        if proposal is None:
            raise KeyError(f"no such proposal: {proposal_id}")
        if proposal["status"] != "PENDING":
            self.audit_log.record(actor=actor, action="decision_refused", resource=proposal_id,
                                   details={"attempted": decision,
                                            "reason": f"proposal is already {proposal['status']}, not PENDING"})
            raise ValueError(f"proposal {proposal_id} is already {proposal['status']} - refusing to overwrite")

        new_status = "APPROVED" if decision == "approve" else "REJECTED"
        proposal["status"] = new_status
        self.audit_log.record(actor=actor, action=decision, resource=proposal_id,
                               details={"new_status": new_status, "reason": reason, "role": role})


if __name__ == "__main__":
    log_path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "audit_log.jsonl")
    if os.path.exists(log_path):
        os.remove(log_path)  # fresh demo run each time
    log = AuditLog(log_path)
    workflow = ApprovalWorkflow(log)

    # Pull real flagged proposals from the Mapping Agent on one sample message.
    here = os.path.dirname(os.path.abspath(__file__))
    msg_path = os.path.join(here, "..", "..", "test-messages", "ADT_A01_missing_dob.hl7")
    with open(msg_path, "r", encoding="utf-8") as fh:
        result = build_proposal(fh.read(), message_label="ADT_A01_missing_dob.hl7")
    flagged = [m for m in result["field_mappings"] if m["needs_human_review"]]
    print(f"Submitting {len(flagged)} flagged proposals from ADT_A01_missing_dob.hl7 for review...\n")

    ids = [workflow.submit_proposal(m, "ADT_A01_missing_dob.hl7") for m in flagged]

    # Scenario 1: a viewer tries to approve - should be denied and logged.
    print("Scenario 1: viewer attempts to approve (should be denied)")
    try:
        workflow.decide(ids[0], "approve", actor="intern:raj", role="viewer")
        print("  UNEXPECTED: this should not have been allowed")
    except PermissionError_ as e:
        print(f"  Correctly denied: {e}")

    # Scenario 2: a reviewer approves one, rejects another.
    print("\nScenario 2: reviewer approves one proposal, rejects another")
    workflow.decide(ids[0], "approve", actor="reviewer:priya", role="reviewer", reason="location display is fine for now")
    print(f"  Approved {ids[0]}")
    if len(ids) > 1:
        workflow.decide(ids[1], "reject", actor="reviewer:priya", role="reviewer", reason="needs a real Location registry first")
        print(f"  Rejected {ids[1]}")

    # Scenario 3: trying to decide on an already-decided proposal - should be refused.
    print("\nScenario 3: re-deciding an already-approved proposal (should be refused)")
    try:
        workflow.decide(ids[0], "reject", actor="reviewer:priya", role="reviewer", reason="changed my mind")
        print("  UNEXPECTED: this should not have been allowed")
    except ValueError as e:
        print(f"  Correctly refused: {e}")

    # Verify the audit log is intact.
    ok, bad_index = log.verify_integrity()
    print(f"\nAudit log integrity check: {'INTACT' if ok else f'BROKEN at entry {bad_index}'}")
    print(f"Total audit entries: {len(log.all_entries())}")

    # Demonstrate what tampering looks like: hand-edit one line in the log file, then
    # re-check integrity - this is the concrete proof that the hash chain actually does
    # something, not just a claim.
    print("\nSimulating tampering: editing one audit entry's 'details' field by hand...")
    with open(log_path, "r", encoding="utf-8") as fh:
        lines = fh.readlines()
    import json
    tampered = json.loads(lines[0])
    tampered["details"]["confidence"] = 0.99  # quietly change a logged fact
    lines[0] = json.dumps(tampered) + "\n"
    with open(log_path, "w", encoding="utf-8") as fh:
        fh.writelines(lines)

    ok, bad_index = log.verify_integrity()
    print(f"Audit log integrity check after tampering: {'INTACT' if ok else f'BROKEN at entry {bad_index}'}")
