"""AI Mapping Agent — proposes HL7 v2 -> FHIR field mappings, with the LLM call stubbed.

WHAT THIS REPLACES: in a traditional interoperability project (including this repo's own
IHIP project), a developer hand-writes static mapping rules once, by reading the HL7 spec
and the FHIR spec side by side, then bakes them into code (a BPL transform, a DTL, a
hand-written function). That code then sits untouched for years. Nobody fully trusts it,
changing it is risky, and the reasoning behind each rule is usually lost. This agent does
that first step instead: given a real HL7 message, it proposes the mapping, in plain
language, with a confidence score — so a human reviews *reasoning*, not raw code.

WHAT THIS DOES NOT DO: it never writes a FHIR resource anywhere, never touches a live
record, and never silently guesses on a field it isn't confident about. Every proposal
carries `needs_human_review`, and anything genuinely ambiguous (a missing field, an
unrecognized code) is marked True rather than filled in with a best guess. This mirrors
the human-approval pattern already used in this repo's IHIP project
(`IntegrationRecommendation` / `ApprovalStatus`) deliberately — it's the mechanism that
makes "AI-driven" safe to say about clinical data, not an afterthought.

NO PAID API: `propose_mapping_stub()` below is a rule-based stand-in for an LLM call,
exactly like `call_llm_stub()` in ai-service/recommendation_agent.py in this same repo's
IHIP project. It mimics what a real LLM would conclude from the same inputs (the parsed
HL7 fields), with the same output shape a real prompt's response would be parsed into.
Swapping it for a real API call later should only mean touching this one function.

HL7 LITERACY, BUILT IN: every field this agent reads is commented with what it actually
means in a hospital's workflow, not just its HL7 field number. Read the FIELD comments
below if you're using this file to learn HL7 — that's half the point of this project.

Run it with:
    cd ai-modernization/mapping_agent
    python mapping_agent.py
"""

from __future__ import annotations

import json
import os
from dataclasses import dataclass, field, asdict


# ---------------------------------------------------------------------------
# Step 1: parse raw HL7 v2 text into segments and fields.
#
# An HL7 v2 message is plain text: one segment per line, fields within a segment
# separated by "|", and (for some fields) components within a field separated by "^".
# There is no HL7 library dependency here on purpose - this parser is intentionally
# minimal so you can read every line of what "parsing HL7" actually means, rather than
# trusting a library's black box. A production system would use a real HL7 library;
# this one is for understanding.
# ---------------------------------------------------------------------------

def parse_hl7(raw_text: str) -> dict[str, list[str]]:
    """Parse raw HL7 text into {segment_name: [field0, field1, field2, ...]}.

    field0 is always the segment name itself (e.g. "PID"), matching HL7's own
    convention that "PID-1" means the FIRST field after the segment name, i.e.
    index 1 in this list, not index 0. This keeps field numbers in code matching
    field numbers in the HL7 spec exactly - no off-by-one translation needed.

    Only the first occurrence of each segment type is kept (fine for the ADT/ORU
    messages in test-messages/, which have exactly one PID and one PV1 each).
    """
    segments: dict[str, list[str]] = {}
    for line in raw_text.strip().splitlines():
        line = line.strip()
        if not line:
            continue
        fields = line.split("|")
        seg_name = fields[0]
        if seg_name not in segments:
            segments[seg_name] = fields
    return segments


def _field(segments: dict[str, list[str]], segment: str, index: int) -> str | None:
    """Return segment[index] if present and non-empty, else None. Never fabricates
    a value - a missing field stays missing, which is exactly what should drive
    `needs_human_review` downstream rather than a filled-in guess."""
    seg = segments.get(segment)
    if seg is None or index >= len(seg):
        return None
    value = seg[index].strip()
    return value or None


def _components(value: str | None) -> list[str]:
    """Split an HL7 field's "^"-separated components, e.g. "DOE^JOHN" -> ["DOE", "JOHN"]."""
    if value is None:
        return []
    return value.split("^")


@dataclass
class FieldMapping:
    hl7_location: str          # e.g. "PID-5"
    hl7_meaning: str           # plain-English description of what the HL7 field is
    hl7_value: str | None      # the raw value found in the message (None if absent)
    fhir_path: str             # e.g. "Patient.name[0].family"
    proposed_value: object     # what would go at that FHIR path
    confidence: float          # 0.0-1.0
    reasoning: str
    needs_human_review: bool


def propose_mapping_stub(segments: dict[str, list[str]]) -> list[FieldMapping]:
    """Stand-in for a real LLM call. Given parsed HL7 segments, propose a field-by-field
    HL7 -> FHIR mapping. Each rule below plays the role a prompted LLM would play - look
    at this field, decide where it goes in FHIR, say how confident you are and why - but
    implemented as explicit pattern-matching so it runs with zero API cost and is fully
    inspectable. This is NOT meant to be clever; it's a plausible, honestly-scored stand-in
    with the right shape.
    """
    proposals: list[FieldMapping] = []

    # --- PID segment: Patient Identification ---------------------------------
    # PID-3: Patient Identifier List. In these messages it's formatted
    # "MRN100234^^^HOSP^MR" - the Medical Record Number, the hospital's internal
    # patient ID (this is what every other system record ties back to).
    mrn_raw = _field(segments, "PID", 3)
    mrn = _components(mrn_raw)[0] if mrn_raw else None
    proposals.append(FieldMapping(
        hl7_location="PID-3",
        hl7_meaning="Patient Identifier List (the hospital's Medical Record Number)",
        hl7_value=mrn_raw,
        fhir_path="Patient.identifier[0].value",
        proposed_value=mrn,
        confidence=0.95 if mrn else 0.0,
        reasoning=(
            f"PID-3's first component ({mrn}) is the MRN, which maps directly to a "
            "FHIR identifier with system set to the hospital's assigning authority."
            if mrn else "PID-3 is empty - no patient identifier present in this message."
        ),
        needs_human_review=not bool(mrn),
    ))

    # PID-5: Patient Name, formatted "FAMILY^GIVEN".
    name_raw = _field(segments, "PID", 5)
    name_parts = _components(name_raw)
    family = name_parts[0] if len(name_parts) > 0 and name_parts[0] else None
    given = name_parts[1] if len(name_parts) > 1 and name_parts[1] else None
    proposals.append(FieldMapping(
        hl7_location="PID-5",
        hl7_meaning="Patient Name (family^given)",
        hl7_value=name_raw,
        fhir_path="Patient.name[0]",
        proposed_value={"family": family, "given": [given] if given else []},
        confidence=0.9 if family else 0.0,
        reasoning=(
            f"Family name '{family}' and given name '{given}' split cleanly from PID-5's "
            "standard two-component format."
            if family else "PID-5 is empty - cannot propose a patient name."
        ),
        needs_human_review=not bool(family and given),
    ))

    # PID-7: Date of Birth, format YYYYMMDD.
    dob_raw = _field(segments, "PID", 7)
    dob_fhir = None
    dob_confidence = 0.0
    dob_reasoning = "PID-7 is empty - date of birth is missing from this message."
    if dob_raw and len(dob_raw) == 8 and dob_raw.isdigit():
        dob_fhir = f"{dob_raw[0:4]}-{dob_raw[4:6]}-{dob_raw[6:8]}"
        dob_confidence = 0.95
        dob_reasoning = f"PID-7 '{dob_raw}' matches HL7's YYYYMMDD date format, reformatted to FHIR's YYYY-MM-DD."
    elif dob_raw:
        dob_confidence = 0.2
        dob_reasoning = f"PID-7 value '{dob_raw}' doesn't match the expected 8-digit YYYYMMDD format - needs manual review."
    proposals.append(FieldMapping(
        hl7_location="PID-7",
        hl7_meaning="Date of Birth (YYYYMMDD)",
        hl7_value=dob_raw,
        fhir_path="Patient.birthDate",
        proposed_value=dob_fhir,
        confidence=dob_confidence,
        reasoning=dob_reasoning,
        needs_human_review=dob_confidence < 0.9,
    ))

    # PID-8: Administrative Sex (M/F/O/U in HL7 2.5).
    sex_raw = _field(segments, "PID", 8)
    sex_map = {"M": "male", "F": "female", "O": "other", "U": "unknown"}
    sex_fhir = sex_map.get(sex_raw) if sex_raw else None
    proposals.append(FieldMapping(
        hl7_location="PID-8",
        hl7_meaning="Administrative Sex (M/F/O/U)",
        hl7_value=sex_raw,
        fhir_path="Patient.gender",
        proposed_value=sex_fhir,
        confidence=0.95 if sex_fhir else (0.0 if not sex_raw else 0.1),
        reasoning=(
            f"HL7 code '{sex_raw}' maps directly to FHIR's standard gender code '{sex_fhir}'."
            if sex_fhir else (
                "PID-8 is empty." if not sex_raw
                else f"HL7 code '{sex_raw}' is not a recognized M/F/O/U value - flagging rather than guessing."
            )
        ),
        needs_human_review=not bool(sex_fhir),
    ))

    # --- PV1 segment: Patient Visit (only if present - ADT_A08 messages in this
    # repo's test set omit PV1 entirely, which is itself meaningful: it means this
    # message is a demographic update with no visit context, not an error). --------
    if "PV1" in segments:
        # PV1-2: Patient Class (I=Inpatient, O=Outpatient, E=Emergency, ...).
        class_raw = _field(segments, "PV1", 2)
        class_map = {"I": "IMP", "O": "AMB", "E": "EMER"}
        class_fhir = class_map.get(class_raw) if class_raw else None
        proposals.append(FieldMapping(
            hl7_location="PV1-2",
            hl7_meaning="Patient Class (I=Inpatient, O=Outpatient, E=Emergency)",
            hl7_value=class_raw,
            fhir_path="Encounter.class",
            proposed_value=class_fhir,
            confidence=0.9 if class_fhir else 0.1,
            reasoning=(
                f"HL7 Patient Class '{class_raw}' maps to FHIR's v3 ActCode '{class_fhir}'."
                if class_fhir else f"Patient Class '{class_raw}' isn't one of the standard I/O/E codes - flagging."
            ),
            needs_human_review=not bool(class_fhir),
        ))

        # PV1-3: Assigned Patient Location, formatted "WARD^ROOM^BED^FACILITY".
        loc_raw = _field(segments, "PV1", 3)
        loc_parts = _components(loc_raw)
        ward = loc_parts[0] if len(loc_parts) > 0 and loc_parts[0] else None
        room = loc_parts[1] if len(loc_parts) > 1 and loc_parts[1] else None
        proposals.append(FieldMapping(
            hl7_location="PV1-3",
            hl7_meaning="Assigned Patient Location (ward^room^bed^facility)",
            hl7_value=loc_raw,
            fhir_path="Encounter.location[0].location.display",
            proposed_value=f"{ward} room {room}" if ward else None,
            confidence=0.8 if ward else 0.0,
            reasoning=(
                f"Ward '{ward}' and room '{room}' read from PV1-3's standard four-component format. "
                "Confidence is 0.8, not higher, because this repo doesn't yet have a Location "
                f"resource registry to resolve '{ward}' to a real FHIR Location reference - this "
                "proposes a display string, not a resolved reference, and a human should confirm "
                "that's acceptable for now."
                if ward else "PV1-3 is empty - no location on this visit record."
            ),
            needs_human_review=True,  # always: resolving to a real Location reference needs a registry we don't have yet
        ))

        # PV1-7: Attending Doctor, formatted "ID^FAMILY^GIVEN".
        doc_raw = _field(segments, "PV1", 7)
        doc_parts = _components(doc_raw)
        doc_family = doc_parts[1] if len(doc_parts) > 1 and doc_parts[1] else None
        proposals.append(FieldMapping(
            hl7_location="PV1-7",
            hl7_meaning="Attending Doctor (id^family^given)",
            hl7_value=doc_raw,
            fhir_path="Encounter.participant[0].individual.display",
            proposed_value=doc_family,
            confidence=0.7 if doc_family else 0.0,
            reasoning=(
                f"Attending doctor surname '{doc_family}' parsed from PV1-7. Same caveat as "
                "location above - this is a display name, not a resolved Practitioner reference."
                if doc_family else "PV1-7 is empty - no attending doctor recorded."
            ),
            needs_human_review=True,
        ))

        # PV1-19: Visit Number - the unique ID for this specific hospital stay.
        visit_raw = _field(segments, "PV1", 19)
        proposals.append(FieldMapping(
            hl7_location="PV1-19",
            hl7_meaning="Visit Number (unique ID for this specific hospital stay, distinct from the MRN)",
            hl7_value=visit_raw,
            fhir_path="Encounter.identifier[0].value",
            proposed_value=visit_raw,
            confidence=0.9 if visit_raw else 0.0,
            reasoning=(
                f"Visit number '{visit_raw}' maps directly to an Encounter identifier."
                if visit_raw else "PV1-19 is empty - no visit number present."
            ),
            needs_human_review=not bool(visit_raw),
        ))
    else:
        proposals.append(FieldMapping(
            hl7_location="PV1",
            hl7_meaning="Patient Visit segment (entire segment)",
            hl7_value=None,
            fhir_path="Encounter",
            proposed_value=None,
            confidence=1.0,
            reasoning=(
                "No PV1 segment in this message at all. That's not an error to patch over - it "
                "means this message doesn't describe a visit (e.g. an ADT^A08 demographic-only "
                "update). Correct behavior is to propose no Encounter resource, not to invent one."
            ),
            needs_human_review=False,
        ))

    return proposals


def build_proposal(raw_hl7: str, message_label: str = "") -> dict:
    """Top-level entry point: parse + propose, returned as one JSON-serializable dict."""
    segments = parse_hl7(raw_hl7)
    msg_type = _field(segments, "MSH", 9) or "UNKNOWN"
    mappings = propose_mapping_stub(segments)
    flagged = [m for m in mappings if m.needs_human_review]
    return {
        "message_label": message_label,
        "hl7_message_type": msg_type,
        "field_mappings": [asdict(m) for m in mappings],
        "summary": {
            "total_fields_considered": len(mappings),
            "flagged_for_human_review": len(flagged),
            "auto_approvable": len(mappings) - len(flagged),
        },
    }


if __name__ == "__main__":
    # Local validation harness: run every sample message in ../../test-messages and print
    # a compact summary, so this can be checked by eye before it's trusted with anything else.
    here = os.path.dirname(os.path.abspath(__file__))
    messages_dir = os.path.join(here, "..", "..", "test-messages")

    files = sorted(f for f in os.listdir(messages_dir) if f.endswith(".hl7"))
    print(f"Found {len(files)} sample HL7 messages in {messages_dir}\n")

    for filename in files:
        path = os.path.join(messages_dir, filename)
        with open(path, "r", encoding="utf-8") as fh:
            raw = fh.read()
        result = build_proposal(raw, message_label=filename)
        s = result["summary"]
        print(f"{filename:32s} type={result['hl7_message_type']:10s} "
              f"fields={s['total_fields_considered']:2d} "
              f"auto={s['auto_approvable']:2d} "
              f"flagged={s['flagged_for_human_review']:2d}")

    # Full detail for one representative message, so the shape of a real proposal is visible.
    sample_path = os.path.join(messages_dir, "ADT_A01_valid.hl7")
    with open(sample_path, "r", encoding="utf-8") as fh:
        sample_result = build_proposal(fh.read(), message_label="ADT_A01_valid.hl7")
    print("\n--- Full detail for ADT_A01_valid.hl7 ---")
    print(json.dumps(sample_result, indent=2))
