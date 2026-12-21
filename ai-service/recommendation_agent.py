"""Recommendation Agent - Phase 4, step 4: proposes a fix, with the LLM call stubbed.

What this proves, building on evidence_gatherer.py: given an exception + its gathered FHIR
evidence, produce a structured recommendation - a proposed action, a confidence score, and the
specific evidence it's based on - in the exact shape a human reviewer (and eventually a UI) will
consume. No Anthropic API key is configured yet, so `call_llm_stub()` below is a deliberate
stand-in: a small rule-based function that mimics what an LLM would conclude from the same
inputs, using the same reasonCode/evidence patterns a real prompt would be built from. Swapping
it for a real `anthropic.Anthropic().messages.create(...)` call later should NOT require
touching anything else in this file - `generate_recommendation()` already speaks the stub's
input/output shape, so that's the one seam to open when an API key exists.

Why stub instead of skip this step entirely: the output schema (proposed_action, confidence,
evidence_cited, reasoning, requires_human_approval) is itself a design decision worth testing
now, against real exceptions and real evidence, rather than guessing it later alongside a live
LLM integration. Getting two unknowns right at once (the schema AND the prompt/model behavior)
is strictly harder than getting one right at a time.

Non-negotiable safety property, unchanged from the architecture doc: this step NEVER writes to
FHIR or to any clinical resource. It only proposes. `requires_human_approval` is hardcoded to
True on every single recommendation this produces - there is no path in this file, stubbed or
real, that sets it to False. The not-yet-built human-approval CLI and the controlled IRIS
execution step are the only components ever allowed to act on a recommendation, and only after a
person says yes. This script DOES write to IRIS in one narrow sense - it persists each
recommendation as its own row via ExceptionAPI.cls's new POST /recommendations route - but that
route only ever inserts into IntegrationRecommendation (Phase 4's new, purely-additive proposal
table), never into anything FHIR or the BPL productions depend on. Persisting a proposal is not
the same thing as acting on one.

Run it with:
    cd ai-service
    python recommendation_agent.py
"""

import asyncio
import os

import httpx
from dotenv import load_dotenv

from evidence_gatherer import gather_all_evidence
from exception_agent import fetch_open_exceptions

load_dotenv()


def call_llm_stub(exception_row: dict, correlation: dict, evidence: dict) -> dict:
    """Stand-in for a real LLM call. Takes exactly what a real prompt would be built from
    (the exception, its correlation data, and the gathered FHIR evidence) and returns exactly
    what a real LLM response would be parsed into - so this function is the one place to change
    when an Anthropic API key is available; nothing downstream needs to know the difference.

    The rules below are deliberately simple pattern-matches on reasonCode, mirroring the same
    reasonCode taxonomy IntegrationException.ClassifyReasonFromText already produces (Phase 3) -
    this is NOT meant to be clever, just a plausible stand-in with the right shape, low enough
    confidence to signal "unverified heuristic", and reasoning text that actually cites the
    evidence passed in rather than being generic.
    """
    reason_code = exception_row.get("reasonCode", "UNKNOWN_ERROR")
    patient = evidence.get("patient")
    encounter = evidence.get("encounter")
    service_request = evidence.get("service_request")

    if reason_code == "ENCOUNTER_NOT_FOUND" or (
        encounter and encounter["status"] == "NOT_FOUND" and patient and patient["status"] == "FOUND"
    ):
        visit_number = correlation.get("visitNumber", "")
        return {
            "proposed_action": (
                f"Do not auto-create an Encounter. Verify visit number '{visit_number}' against "
                "the hospital's own admission records - it likely either has a typo, or this "
                "patient was never admitted through AD01 under this visit number."
            ),
            "confidence": 0.6,
            "evidence_cited": ["patient", "encounter"],
            "reasoning": (
                f"FHIR confirms the Patient exists (match_count={patient['match_count']}) but no "
                f"Encounter matches visit number '{visit_number}' for that patient "
                f"(match_count={encounter['match_count']}). The patient side is fine; the "
                "problem is specific to this visit number."
            ),
        }

    if reason_code == "PATIENT_NOT_FOUND" or (patient and patient["status"] == "NOT_FOUND"):
        mrn = correlation.get("patientIdentifier", "")
        return {
            "proposed_action": (
                f"Do not auto-create a Patient. Confirm MRN '{mrn}' against the hospital's "
                "master patient index before taking any action - either the MRN was mistyped, "
                "or this patient genuinely was never admitted."
            ),
            "confidence": 0.6,
            "evidence_cited": ["patient"],
            "reasoning": f"FHIR search for MRN '{mrn}' returned zero matches.",
        }

    if reason_code == "PARSE_ERROR":
        return {
            "proposed_action": (
                "No FHIR action possible or needed - the message failed structural validation "
                "before any identifiers could be extracted. Return the message to the sending "
                "system for correction."
            ),
            "confidence": 0.7,
            "evidence_cited": [],
            "reasoning": (
                "Correlation data is empty because parsing failed before ClaimMessage ran, so "
                "there was nothing to search FHIR for. This is a data-quality issue at the "
                "source, not something FHIR state can confirm or refute."
            ),
        }

    if service_request and service_request["status"] == "NOT_FOUND":
        order_number = correlation.get("fillerOrderNumber", "")
        return {
            "proposed_action": (
                f"Confirm filler order number '{order_number}' was actually placed - no "
                "matching ServiceRequest exists in FHIR yet."
            ),
            "confidence": 0.5,
            "evidence_cited": ["service_request"],
            "reasoning": f"FHIR search for filler order number '{order_number}' returned zero matches.",
        }

    return {
        "proposed_action": "Flag for manual review - no specific pattern matched.",
        "confidence": 0.3,
        "evidence_cited": list(evidence.keys()),
        "reasoning": (
            f"reasonCode '{reason_code}' with this evidence combination doesn't match any of "
            "the known patterns this stub recognizes."
        ),
    }


def generate_recommendation(package: dict) -> dict:
    """Wraps call_llm_stub() with the one rule that must never move, stub or real: every
    recommendation requires human approval before anything acts on it. No confidence score,
    however high, ever bypasses that."""
    row = package["exception"]
    recommendation = call_llm_stub(row, package["correlation"], package["evidence"])
    recommendation["requires_human_approval"] = True
    return recommendation


def persist_recommendation(package: dict, recommendation: dict) -> tuple[bool, str]:
    """POST one recommendation to IRIS's ExceptionAPI.cls (new /recommendations route), so it
    exists as a durable, queryable IntegrationRecommendation row instead of only ever being
    stdout. Returns (success, message) rather than raising - a failed POST here shouldn't crash
    the whole run or hide the recommendation from the person watching the terminal; it's printed
    either way (see _print_recommendation), and this just adds whether persistence also worked.

    Uses the exact same base URL/credentials as exception_agent.py's fetch_open_exceptions -
    same Web Application, same HTTP Basic Auth account."""
    import json

    base_url = os.environ.get("IHIP_API_BASE_URL", "http://localhost:52773/ihip-api")
    username = os.environ.get("IHIP_API_USERNAME", "")
    password = os.environ.get("IHIP_API_PASSWORD", "")
    url = f"{base_url.rstrip('/')}/recommendations"

    row = package["exception"]
    payload = {
        "exceptionId": row["id"],
        "sourceConfigName": row["sourceConfigName"],
        "proposedAction": recommendation["proposed_action"],
        "confidence": recommendation["confidence"],
        "evidenceCited": json.dumps(recommendation["evidence_cited"]),
        "reasoning": recommendation["reasoning"],
        "generatedBy": "rule_based_stub_v1",
    }

    try:
        response = httpx.post(url, json=payload, auth=(username, password), timeout=15.0)
    except httpx.RequestError as exc:
        return False, f"could not reach {url}: {exc}"

    if response.status_code != 200:
        return False, f"HTTP {response.status_code}: {response.text[:300]}"

    try:
        body = response.json()
    except ValueError:
        return False, f"response wasn't valid JSON: {response.text[:300]}"

    if not body.get("success"):
        return False, body.get("error", "IRIS reported failure with no error message")

    return True, "saved"


def _print_recommendation(package: dict, recommendation: dict, persist_result: tuple[bool, str] | None) -> None:
    row = package["exception"]
    print(f"=== Recommendation for IntegrationException #{row['id']} ({row['sourceConfigName']}) ===")
    print(f"  Proposed action:  {recommendation['proposed_action']}")
    print(f"  Confidence:       {recommendation['confidence']:.0%}")
    print(f"  Evidence cited:   {recommendation['evidence_cited'] or '(none)'}")
    print(f"  Reasoning:        {recommendation['reasoning']}")
    print(f"  Requires human approval: {recommendation['requires_human_approval']}")
    print("  (STUBBED - no LLM was called; see recommendation_agent.py's call_llm_stub)")
    if persist_result is not None:
        success, message = persist_result
        print(f"  Persisted to IntegrationRecommendation: {'yes' if success else 'NO - ' + message}")
    print()


def main():
    print("Fetching open exceptions, gathering FHIR evidence, and generating (stubbed) AI")
    print("recommendations for each...\n")
    exceptions = fetch_open_exceptions()

    if not exceptions:
        print("No open exceptions found - nothing to recommend on.")
        return

    packages = asyncio.run(gather_all_evidence(exceptions))
    for package in packages:
        recommendation = generate_recommendation(package)
        persist_result = persist_recommendation(package, recommendation)
        _print_recommendation(package, recommendation, persist_result)


if __name__ == "__main__":
    main()
