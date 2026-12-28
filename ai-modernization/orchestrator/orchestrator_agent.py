"""Orchestrator Agent - the natural-language front door over components 1-4, with the
intent-routing LLM call stubbed, same pattern as every other agent in this project
(call_llm_stub in IHIP's recommendation_agent.py, propose_mapping_stub in mapping_agent.py).

NO PAID API, HELD THE SAME WAY AS EVERY PRIOR DECISION IN THIS PROJECT: a real version of
this would send the user's question to an LLM and ask it to pick a tool and arguments
(the "function calling" / "tool use" pattern). classify_intent_stub() below is a rule-based
stand-in for exactly that one call - same input (a natural-language question), same output
shape (an intent name + extracted arguments + confidence), so swapping in a real model call
later touches only this one function, not anything that calls it.

WHAT THIS ACTUALLY ORCHESTRATES - the four components built so far, each already proven
independently:
  - mapping   -> mapping_agent.build_proposal()          (component 1)
  - validate  -> validation_agent.validate_one()          (component 2)
  - approve / reject / audit -> security_audit's ApprovalWorkflow + AuditLog (component 3)
  - knowledge -> Vector Search, via IRIS if available, else a local fallback using the
                 SAME embedding_stub.py the IRIS side uses (component 4) - this fallback
                 exists ONLY so this orchestrator can be demonstrated end-to-end in this
                 sandbox, which has no IRIS instance; on your machine, wire search_knowledge()
                 to vector_search/load_and_search.py's search() instead, which is the real,
                 IRIS-backed path.

Run it with:
    cd ai-modernization/orchestrator
    python orchestrator_agent.py
"""

from __future__ import annotations

import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "mapping_agent"))
sys.path.insert(0, os.path.join(HERE, "..", "validation_agent"))
sys.path.insert(0, os.path.join(HERE, "..", "security_audit"))
sys.path.insert(0, os.path.join(HERE, "..", "vector_search"))

from mapping_agent import build_proposal  # noqa: E402
from validation_agent import validate_one  # noqa: E402
from access_control import PermissionError_  # noqa: E402
from audit_log import AuditLog  # noqa: E402
from approval_workflow import ApprovalWorkflow  # noqa: E402
from embedding_stub import embed_text, cosine_similarity  # noqa: E402


MESSAGES_DIR = os.path.join(HERE, "..", "..", "test-messages")

# The same knowledge base as vector_search/load_and_search.py, duplicated here ONLY as the
# sandbox fallback described above - on IRIS, this orchestrator should call the real
# VECTOR_COSINE search instead of this dict.
_FALLBACK_KNOWLEDGE_BASE = {
    "pv1_patient_class": "PV1-2 Patient Class: I means Inpatient admission, O means Outpatient, E means Emergency visit.",
    "ward3_location": "WARD3 is a general medicine ward at General Hospital, assigned via PV1-3 patient location.",
    "fhir_encounter_class": "FHIR Encounter.class uses the v3 ActCode value set: IMP for inpatient encounter, AMB for ambulatory.",
    "pid_administrative_sex": "PID-8 Administrative Sex uses codes M, F, O, U which map to FHIR Patient.gender male, female, other, unknown.",
    "visit_number_meaning": "The visit number in PV1-19 uniquely identifies one hospital stay, distinct from the patient's permanent MRN.",
}


def _find_message_filename(question: str) -> str | None:
    """Looks for something that matches one of the known test-messages filenames (with or
    without .hl7) inside the question text."""
    for fname in os.listdir(MESSAGES_DIR):
        if not fname.endswith(".hl7"):
            continue
        stem = fname[:-4]
        if fname in question or stem in question:
            return fname
    return None


def classify_intent_stub(question: str) -> dict:
    """Stand-in for an LLM's tool-selection call. Pattern-matches on keywords to decide
    which of the four components the question is really asking about, and pulls out
    whatever argument (a message filename, a proposal id) it can find in the text."""
    q = question.lower()
    msg_filename = _find_message_filename(question)

    if any(w in q for w in ("approve", "reject")) and any(w in q for w in ("proposal", "mapping")):
        decision = "approve" if "approve" in q else "reject"
        id_match = re.search(r"\b([0-9a-f]{8})\b", q)
        return {"intent": "decide", "decision": decision,
                "proposal_id": id_match.group(1) if id_match else None,
                "confidence": 0.8 if id_match else 0.3,
                "reasoning": f"Question asks to {decision} a proposal" + (
                    f" ({id_match.group(1)})" if id_match else ", but no proposal id was found in the text")}

    if any(w in q for w in ("audit", "who approved", "who decided", "log")):
        return {"intent": "audit", "confidence": 0.85,
                "reasoning": "Question is about the decision history / audit trail, not a specific field or message."}

    if any(w in q for w in ("match", "legacy", "golden", "trust", "validate")) and msg_filename:
        return {"intent": "validate", "message_filename": msg_filename, "confidence": 0.85,
                "reasoning": f"Question asks whether {msg_filename}'s mapping can be trusted against the legacy pipeline's known behavior."}

    if any(w in q for w in ("flagged", "why", "mapping", "field", "confidence")) and msg_filename:
        return {"intent": "mapping", "message_filename": msg_filename, "confidence": 0.85,
                "reasoning": f"Question is about specific field mappings in {msg_filename}."}

    if any(w in q for w in ("what does", "what is", "mean", "code")):
        return {"intent": "knowledge", "confidence": 0.7,
                "reasoning": "Question is asking what a code or field means - a knowledge-base lookup, not a specific message."}

    return {"intent": "unknown", "confidence": 0.0,
            "reasoning": "Couldn't confidently match this question to mapping, validation, knowledge, audit, or decide."}


class OrchestratorAgent:
    def __init__(self, audit_log_path: str):
        self.workflow = ApprovalWorkflow(AuditLog(audit_log_path))

    def _read_message(self, filename: str) -> str:
        with open(os.path.join(MESSAGES_DIR, filename), "r", encoding="utf-8") as fh:
            return fh.read()

    def search_knowledge(self, query: str, top_n: int = 1) -> list[tuple[str, str, float]]:
        """Sandbox fallback only - see module docstring. On IRIS, call
        vector_search/load_and_search.py's search() instead."""
        query_vec = embed_text(query)
        scored = [
            (text, key, cosine_similarity(query_vec, embed_text(text)))
            for key, text in _FALLBACK_KNOWLEDGE_BASE.items()
        ]
        scored.sort(key=lambda t: t[2], reverse=True)
        return scored[:top_n]

    def answer(self, question: str) -> str:
        intent = classify_intent_stub(question)

        if intent["intent"] == "mapping":
            result = build_proposal(self._read_message(intent["message_filename"]),
                                     message_label=intent["message_filename"])
            flagged = [m for m in result["field_mappings"] if m["needs_human_review"]]
            if not flagged:
                return f"No fields were flagged for review in {intent['message_filename']}."
            lines = [f"{m['hl7_location']}: {m['reasoning']}" for m in flagged]
            return f"{len(flagged)} field(s) flagged in {intent['message_filename']}:\n  " + "\n  ".join(lines)

        if intent["intent"] == "validate":
            result = validate_one(intent["message_filename"], self._read_message(intent["message_filename"]))
            return f"Verdict for {intent['message_filename']}: {result['verdict']} — {result['detail']}"

        if intent["intent"] == "knowledge":
            matches = self.search_knowledge(question, top_n=1)
            text, key, score = matches[0]
            return f"Closest match ({key}, score={score:.3f}): {text}"

        if intent["intent"] == "audit":
            entries = self.workflow.audit_log.all_entries()
            if not entries:
                return "The audit log is empty - no proposals have been submitted or decided yet."
            lines = [f"{e.actor} -> {e.action} on {e.resource}" for e in entries[-5:]]
            return f"Last {len(lines)} audit entries:\n  " + "\n  ".join(lines)

        if intent["intent"] == "decide":
            if not intent.get("proposal_id"):
                return "I couldn't find a proposal id in that question - please include the 8-character id."
            try:
                self.workflow.decide(intent["proposal_id"], intent["decision"],
                                      actor="orchestrator_user", role="reviewer")
                return f"Proposal {intent['proposal_id']} has been {intent['decision']}d."
            except (PermissionError_, ValueError, KeyError) as e:
                return f"Could not {intent['decision']} proposal {intent.get('proposal_id')}: {e}"

        return ("I couldn't confidently match that question to a known capability "
                f"(reasoning: {intent['reasoning']}). Try asking about a specific message's "
                "mapping, whether it matches the legacy pipeline, what a code means, or the audit log.")


if __name__ == "__main__":
    log_path = os.path.join(HERE, "demo_audit_log.jsonl")
    if os.path.exists(log_path):
        os.remove(log_path)
    orchestrator = OrchestratorAgent(log_path)

    # Seed one real proposal so the "decide" and "audit" demo questions have something to act on.
    sample_result = build_proposal(orchestrator._read_message("ADT_A01_missing_dob.hl7"),
                                    message_label="ADT_A01_missing_dob.hl7")
    flagged = [m for m in sample_result["field_mappings"] if m["needs_human_review"]]
    seeded_id = orchestrator.workflow.submit_proposal(flagged[0], "ADT_A01_missing_dob.hl7")

    demo_questions = [
        "Why was PID-7 flagged in ADT_A01_missing_dob.hl7?",
        "Does ADT_A01_valid.hl7 match the legacy pipeline?",
        "What does patient class I mean?",
        f"Approve proposal {seeded_id}",
        "Show me the audit log",
        "What's the weather like today?",  # deliberately unanswerable - proves 'unknown' path works
    ]

    for q in demo_questions:
        print(f"Q: {q}")
        print(f"A: {orchestrator.answer(q)}\n")
