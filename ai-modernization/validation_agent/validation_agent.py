"""Validation / Golden-Record Agent — checks the AI Mapping Agent's proposals against a
known-correct reference before anyone is asked to trust them.

WHY THIS EXISTS: a real migration never cuts over on faith. Before an AI-proposed mapping
replaces (or merely assists) a hand-coded one, you run the same input through both and
diff the result. Here, the "legacy system" is literally this repo's own IHIP project —
its test-messages/README.md documents, message by message, exactly what the hand-written
BPL pipeline does: which FHIR resources it creates, which fields it fails on, and why.
That table is the golden record this agent diffs the Mapping Agent's proposals against.

WHAT THIS AGENT ACTUALLY CHECKS, per message:
 1. Did the Mapping Agent flag the SAME problem the legacy pipeline rejected the message
    for (e.g. missing DOB)? If so, that's agreement - the AI layer independently caught
    what hand-written validation code also catches.
 2. Did the Mapping Agent propose field VALUES that match what the legacy pipeline wrote
    to FHIR? A mismatch here is a real bug in the Mapping Agent, not a style difference.
 3. Did the legacy pipeline fail for a reason the Mapping Agent CAN'T see - a business-rule
    lookup (e.g. "this MRN was never admitted") rather than a field-format problem? This is
    an important distinction to keep honest: the Mapping Agent only checks whether a field
    can be parsed and mapped, not whether the record it refers to exists elsewhere. Flagging
    these as a different category (instead of silently calling them a "pass") is the whole
    point of a golden-record check - it stops you from overclaiming what the AI layer covers.

HONEST SCOPE LIMIT: the Mapping Agent (mapping_agent.py) currently only maps PID/PV1 into
Patient/Encounter. It does not yet parse OBR/OBX segments into Observation/DiagnosticReport,
so the three ORU_R01_*.hl7 lab-result messages are marked NOT_APPLICABLE below rather than
compared against field values the Mapping Agent was never built to produce. Claiming a
"pass" on a comparison it can't actually do would defeat the purpose of this agent.

Run it with:
    cd ai-modernization/validation_agent
    python validation_agent.py
"""

from __future__ import annotations

import json
import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "mapping_agent"))
from mapping_agent import build_proposal  # noqa: E402


# ---------------------------------------------------------------------------
# The golden record: transcribed directly from test-messages/README.md's
# "Expected outcome" column (the hand-written IHIP/BPL pipeline's documented
# behavior). This is the "legacy system" this project is meant to modernize -
# NOT invented here, but copied from what the existing pipeline already proves
# it does, message by message.
# ---------------------------------------------------------------------------

EXPECTED = {
    "ADT_A01_valid.hl7": {
        "legacy_status": "COMPLETED",
        "legacy_fields": {
            "mrn": "MRN100234", "family": "DOE", "given": "JOHN",
            "dob": "1985-06-15", "gender": "male", "visit_number": "V20261205001",
        },
    },
    "ADT_A01_duplicate.hl7": {
        "legacy_status": "DEDUPED",  # MessageRegistry rejects it before any FHIR work
        "legacy_fields": None,
        "note": "Duplicate detection happens at the MessageRegistry layer, keyed on "
                "(sending app, facility, control ID) - not a field-mapping concern at all.",
    },
    "ADT_A01_missing_dob.hl7": {
        "legacy_status": "FAILED",
        "legacy_failure_field": "PID-7",
        "legacy_failure_reason": "Date of Birth is missing",
        "legacy_fields": None,
    },
    "ADT_A08_valid_update.hl7": {
        "legacy_status": "COMPLETED",
        "legacy_fields": {
            "mrn": "MRN100234", "family": "DOE", "given": "JOHNATHAN",
            "dob": "1985-06-15", "gender": "male",
        },
    },
    "ADT_A08_unknown_mrn.hl7": {
        "legacy_status": "FAILED",
        "legacy_failure_field": None,  # not a field problem - a lookup problem
        "legacy_failure_reason": "No FHIR Patient matches this MRN (business-rule lookup, not a field-format issue)",
        "legacy_fields": None,
    },
    "ADT_A03_valid_discharge.hl7": {
        "legacy_status": "COMPLETED",
        "legacy_fields": {
            "mrn": "MRN100234", "family": "DOE", "given": "JOHN",
            "dob": "1985-06-15", "gender": "male", "visit_number": "V20261205001",
        },
    },
    "ADT_A03_unknown_visit.hl7": {
        "legacy_status": "FAILED",
        "legacy_failure_field": None,
        "legacy_failure_reason": "No existing FHIR Encounter matches this Patient and Visit Number (lookup, not a field-format issue)",
        "legacy_fields": None,
    },
    "ORU_R01_valid_labresult.hl7": {"legacy_status": "NOT_APPLICABLE"},
    "ORU_R01_duplicate.hl7": {"legacy_status": "NOT_APPLICABLE"},
    "ORU_R01_missing_value.hl7": {"legacy_status": "NOT_APPLICABLE"},
}


def _extract_fields(mapping_result: dict) -> dict:
    """Pull the Mapping Agent's proposed values into the same flat shape as EXPECTED's
    legacy_fields, so the two can be diffed directly field by field."""
    out: dict[str, object] = {}
    for m in mapping_result["field_mappings"]:
        loc = m["hl7_location"]
        val = m["proposed_value"]
        if loc == "PID-3":
            out["mrn"] = val
        elif loc == "PID-5":
            if isinstance(val, dict):
                out["family"] = val.get("family")
                given_list = val.get("given") or []
                out["given"] = given_list[0] if given_list else None
        elif loc == "PID-7":
            out["dob"] = val
        elif loc == "PID-8":
            out["gender"] = val
        elif loc == "PV1-19":
            out["visit_number"] = val
    return out


def validate_one(filename: str, raw_hl7: str) -> dict:
    expected = EXPECTED.get(filename)
    mapping_result = build_proposal(raw_hl7, message_label=filename)

    if expected is None:
        return {"filename": filename, "verdict": "NO_GOLDEN_RECORD", "detail": "No expected outcome on file for this message."}

    status = expected["legacy_status"]

    if status == "NOT_APPLICABLE":
        return {
            "filename": filename,
            "verdict": "NOT_APPLICABLE",
            "detail": "Mapping Agent doesn't parse OBR/OBX yet - lab-result (Observation/"
                      "DiagnosticReport) mapping isn't built, so there's nothing honest to "
                      "compare here. Flagging this instead of a false pass.",
        }

    if status == "DEDUPED":
        return {
            "filename": filename,
            "verdict": "OUT_OF_SCOPE",
            "detail": expected.get("note", "Handled by message-registry deduplication, not field mapping."),
        }

    if status == "FAILED":
        failure_field = expected.get("legacy_failure_field")
        if failure_field:
            # A field-format failure - the Mapping Agent SHOULD have flagged this exact field.
            matched = any(
                m["hl7_location"] == failure_field and m["needs_human_review"]
                for m in mapping_result["field_mappings"]
            )
            verdict = "AGREES_WITH_LEGACY_FAILURE" if matched else "MISSED_LEGACY_FAILURE"
            detail = (
                f"Legacy pipeline failed on {failure_field} ('{expected['legacy_failure_reason']}'). "
                + ("Mapping Agent independently flagged the same field for human review - good agreement."
                   if matched else
                   "Mapping Agent did NOT flag this field - this is a real gap to fix before trusting it.")
            )
        else:
            # A business-rule/lookup failure - outside what field mapping can ever see.
            verdict = "NEEDS_BUSINESS_VALIDATION_LAYER"
            detail = (
                f"Legacy pipeline failed for a reason the Mapping Agent cannot see by design: "
                f"'{expected['legacy_failure_reason']}'. The message's fields are well-formed "
                "(the Mapping Agent correctly reports high confidence / few flags), but this "
                "message would still fail downstream because the referenced record doesn't "
                "exist - that's a job for a lookup/business-validation step, not field mapping. "
                "Keeping this distinct matters: it stops the Mapping Agent's clean result from "
                "being read as 'this message will succeed.'"
            )
        return {"filename": filename, "verdict": verdict, "detail": detail}

    # status == "COMPLETED": diff actual proposed values against the golden record, field by field.
    proposed = _extract_fields(mapping_result)
    expected_fields = expected["legacy_fields"]
    diffs = {}
    for key, expected_value in expected_fields.items():
        actual_value = proposed.get(key)
        if actual_value != expected_value:
            diffs[key] = {"expected": expected_value, "proposed": actual_value}

    verdict = "GOLDEN_MATCH" if not diffs else "FIELD_VALUE_MISMATCH"
    detail = (
        "Every field the Mapping Agent proposed matches what the legacy pipeline actually wrote to FHIR."
        if not diffs else f"Mismatch on: {', '.join(diffs.keys())} - needs investigation before trust."
    )
    return {"filename": filename, "verdict": verdict, "detail": detail, "diffs": diffs or None}


if __name__ == "__main__":
    here = os.path.dirname(os.path.abspath(__file__))
    messages_dir = os.path.join(here, "..", "..", "test-messages")
    files = sorted(f for f in os.listdir(messages_dir) if f.endswith(".hl7"))

    results = []
    for filename in files:
        with open(os.path.join(messages_dir, filename), "r", encoding="utf-8") as fh:
            raw = fh.read()
        results.append(validate_one(filename, raw))

    print(f"{'file':32s} {'verdict':30s} detail")
    print("-" * 110)
    for r in results:
        print(f"{r['filename']:32s} {r['verdict']:30s} {r['detail'][:60]}")

    counts: dict[str, int] = {}
    for r in results:
        counts[r["verdict"]] = counts.get(r["verdict"], 0) + 1
    print("\nSummary:", json.dumps(counts, indent=2))
