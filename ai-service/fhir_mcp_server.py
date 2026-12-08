"""FHIR Agent - Phase 4, step 2. A real MCP (Model Context Protocol) server.

What an MCP server actually is, in one sentence: a small process that exposes a fixed set of
named, typed functions ("tools") over a standard protocol, so any MCP-speaking client (Claude
Desktop, Claude Code, a custom Python script using the `mcp` client library) can discover what
tools exist and call them - without that client needing to know anything about FHIR, HTTP, or
this specific hospital's identifier systems. The LLM only ever sees "search_encounter_by_visit(
visit_number, patient_mrn)" and its docstring; it never sees or writes raw HTTP.

Why this matters architecturally (see docs/IHIP-ARCHITECTURE.md, "Future intelligent workflow"):
this file defines EVERY tool the FHIR Agent can ever use, and every one of them is a GET. There
is no search_and_update, no create, no delete tool here - on purpose. An AI agent calling this
server is architecturally incapable of writing to FHIR, no matter what it decides to do, because
the capability to write simply does not exist in this process. That is a much stronger safety
guarantee than "the AI was told not to write" - it cannot, full stop. The only thing in this
whole Phase 4 pipeline that is allowed to write to a clinical resource is the (not yet built)
IRIS execution step, and only after a human approves.

Every tool here reuses the exact same FHIR identifier systems already used throughout this
project's ObjectScript (see FHIREncounterOperation.cls / FHIRPatientOperation.cls / OR01.cls):
  - Patient MRN:            https://hospital.example/mrn
  - Encounter visit number: https://hospital.example/visit-number
  - ServiceRequest/OBR:     https://hospital.example/filler-order-number
This is deliberate - the FHIR Agent needs to be able to find the *same* resources the HL7
pipeline created, using the *same* identifiers, or it would be investigating the wrong data.

Run standalone (stdio transport, the MCP default - a client launches this script itself and
talks to it over stdin/stdout, so there's nothing to "start" separately in normal use):
    cd ai-service
    pip install -r requirements.txt
    python fhir_mcp_server.py
To try it without a full MCP client, use the official inspector:
    npx @modelcontextprotocol/inspector python fhir_mcp_server.py
"""

import os

import httpx
from dotenv import load_dotenv
from mcp.server.fastmcp import FastMCP

load_dotenv()

FHIR_BASE_URL = os.environ.get("FHIR_BASE_URL", "https://hapi.fhir.org/baseR4")

MRN_SYSTEM = "https://hospital.example/mrn"
VISIT_NUMBER_SYSTEM = "https://hospital.example/visit-number"
FILLER_ORDER_NUMBER_SYSTEM = "https://hospital.example/filler-order-number"

mcp = FastMCP("ihip-fhir-agent")


def _get(path: str, params: dict | None = None) -> dict:
    """Shared GET helper. Every tool below calls this and nothing else reaches the network -
    one place to audit confirms every outbound call is a read."""
    url = f"{FHIR_BASE_URL}/{path.lstrip('/')}"
    try:
        response = httpx.get(url, params=params, headers={"Accept": "application/fhir+json"}, timeout=15.0)
    except httpx.RequestError as exc:
        return {"error": f"Could not reach FHIR server: {exc}"}

    if response.status_code >= 400:
        return {
            "error": f"FHIR server returned HTTP {response.status_code}",
            "body": response.text[:1000],
        }

    try:
        return response.json()
    except ValueError:
        return {"error": "FHIR server response was not valid JSON", "body": response.text[:1000]}


@mcp.tool()
def search_patient_by_mrn(mrn: str) -> dict:
    """Search for a FHIR Patient by hospital MRN. Read-only. Returns the raw FHIR Bundle - check
    Bundle.total / len(Bundle.entry): 0 means no match, more than 1 means the MRN is ambiguous
    (which is itself useful evidence for a PATIENT_NOT_FOUND or MULTIPLE_PATIENTS_FOUND
    exception)."""
    return _get("Patient", {"identifier": f"{MRN_SYSTEM}|{mrn}"})


@mcp.tool()
def search_encounter_by_visit(visit_number: str, patient_mrn: str) -> dict:
    """Search for a FHIR Encounter by hospital visit number, scoped to a specific patient's MRN
    (matching exactly how FHIREncounterOperation.cls searches during A03 discharge). Read-only.
    Returns the raw FHIR Bundle."""
    return _get(
        "Encounter",
        {
            "identifier": f"{VISIT_NUMBER_SYSTEM}|{visit_number}",
            "patient.identifier": f"{MRN_SYSTEM}|{patient_mrn}",
        },
    )


@mcp.tool()
def search_service_request_by_order(filler_order_number: str) -> dict:
    """Search for a FHIR ServiceRequest by the lab order's filler order number (OBR-3, used by
    OR01 when building the original ServiceRequest). Read-only. Returns the raw FHIR Bundle."""
    return _get("ServiceRequest", {"identifier": f"{FILLER_ORDER_NUMBER_SYSTEM}|{filler_order_number}"})


@mcp.tool()
def get_resource_by_reference(reference: str) -> dict:
    """Fetch any single FHIR resource directly by its reference, e.g. "Encounter/4521" or
    "Observation/9981" - the same form stored in IntegrationException.CorrelationContext or
    returned inside a Bundle entry's fullUrl/resource. Read-only."""
    return _get(reference)


if __name__ == "__main__":
    mcp.run()
