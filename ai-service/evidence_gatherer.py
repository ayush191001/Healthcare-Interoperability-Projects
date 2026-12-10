"""Evidence Gatherer - Phase 4, step 3: wires the Exception Agent to the FHIR Agent.

What this proves, building on the two pieces already validated separately: `exception_agent.py`
can read IRIS's own failure records, and `fhir_mcp_server.py` can search the live FHIR state for
the same identifiers IRIS used. Neither one knew about the other. This script is the first thing
that connects them - for every open exception, it looks at whatever business identifiers IRIS
recorded in `CorrelationContext` (patient MRN, visit number, filler order number) at the moment
of failure, and asks the FHIR Agent what the *current* FHIR state actually looks like for those
identifiers. That combination - "here's what IRIS says went wrong" + "here's what's really out
there in FHIR right now" - is the "evidence" an AI recommendation step will eventually reason
over. This script still does no AI/LLM reasoning itself; it only assembles the evidence package
and prints it, so the assembly logic can be checked by a human before anything is layered on top
of it.

Still entirely read-only, same as its two building blocks: it only ever calls the FHIR Agent's
search tools (all GETs) and IRIS's ExceptionAPI (also a GET). Nothing here writes anywhere.

Important distinction this script is careful to preserve: a FHIR search can come back three
ways, not two -
  - FOUND     - the resource exists (Bundle.total > 0)
  - NOT_FOUND - the search genuinely succeeded and found nothing (Bundle.total == 0)
  - ERROR     - the search itself failed (network problem, FHIR server down, bad request) and we
                simply don't know whether the resource exists
Collapsing ERROR into NOT_FOUND would be actively dangerous later: an AI recommendation step
must never conclude "this patient doesn't exist, create one" when the real situation was "the
FHIR server was unreachable for a few seconds."

Also deliberately conservative about *which* FHIR Agent tools it calls for a given exception: it
only calls a tool when the correlation data that tool needs is actually present and non-empty.
An AD01 exception carries no correlation context at all (see IntegrationException.cls's
RaiseException call in AD01.cls), so it gets an evidence package with an empty `evidence` dict
rather than a batch of pointless empty searches.

Run it with:
    cd ai-service
    pip install -r requirements.txt   # needs mcp<2 - see requirements.txt's comment on why
    python evidence_gatherer.py
"""

import asyncio
import json
import sys

from mcp import ClientSession, StdioServerParameters
from mcp.client.stdio import stdio_client

from exception_agent import fetch_open_exceptions


def _extract_json(result) -> dict | None:
    """Pull the JSON dict out of an MCP CallToolResult's text content. Returns None if the MCP
    call itself failed (result.isError) or the content wasn't parseable JSON - both of which the
    caller must treat as "we don't know", not as "not found"."""
    if result.isError:
        return None
    for block in result.content:
        text = getattr(block, "text", None)
        if text is not None:
            try:
                return json.loads(text)
            except ValueError:
                return None
    return None


def _classify_bundle(bundle: dict | None) -> tuple[str, int]:
    """Turn a FHIR search Bundle (or None, or an error dict from fhir_mcp_server.py's _get
    helper) into (status, match_count). status is one of FOUND / NOT_FOUND / ERROR - see the
    module docstring for why this stays three-valued rather than collapsing to a bool."""
    if bundle is None:
        return "ERROR", 0
    if "error" in bundle:
        return "ERROR", 0
    total = bundle.get("total", 0) or 0
    return ("FOUND" if total > 0 else "NOT_FOUND"), total


async def gather_evidence_for_exception(session: ClientSession, exception_row: dict) -> dict:
    """Given one IntegrationException row, call whichever FHIR Agent tools make sense based on
    what correlation data is actually present, and return an evidence package combining the
    original exception with what was (or wasn't, or couldn't be confirmed to be) found."""
    raw_correlation = exception_row.get("correlationContext") or ""
    try:
        correlation = json.loads(raw_correlation) if raw_correlation else {}
    except ValueError:
        correlation = {}

    patient_mrn = correlation.get("patientIdentifier") or ""
    visit_number = correlation.get("visitNumber") or ""
    filler_order_number = correlation.get("fillerOrderNumber") or ""

    evidence = {}

    if patient_mrn:
        result = await session.call_tool("search_patient_by_mrn", {"mrn": patient_mrn})
        status, count = _classify_bundle(_extract_json(result))
        evidence["patient"] = {"status": status, "match_count": count}

    if visit_number and patient_mrn:
        result = await session.call_tool(
            "search_encounter_by_visit",
            {"visit_number": visit_number, "patient_mrn": patient_mrn},
        )
        status, count = _classify_bundle(_extract_json(result))
        evidence["encounter"] = {"status": status, "match_count": count}

    if filler_order_number:
        result = await session.call_tool(
            "search_service_request_by_order",
            {"filler_order_number": filler_order_number},
        )
        status, count = _classify_bundle(_extract_json(result))
        evidence["service_request"] = {"status": status, "match_count": count}

    return {"exception": exception_row, "correlation": correlation, "evidence": evidence}


async def gather_all_evidence(exceptions: list[dict]) -> list[dict]:
    """Open ONE FHIR Agent subprocess/session and reuse it across every exception, rather than
    paying the MCP handshake cost once per exception."""
    server_params = StdioServerParameters(command=sys.executable, args=["fhir_mcp_server.py"])

    packages = []
    async with stdio_client(server_params) as (read, write):
        async with ClientSession(read, write) as session:
            await session.initialize()
            for row in exceptions:
                packages.append(await gather_evidence_for_exception(session, row))
    return packages


def _print_evidence_package(package: dict) -> None:
    row = package["exception"]
    print(f"=== IntegrationException #{row['id']} ({row['sourceConfigName']}) ===")
    print(f"  Reason:      {row['reasonCode']}  [{row['category']}]")
    error_text = row.get("errorText") or ""
    print(f"  Error:       {error_text[:200]}")
    print(f"  Correlation: {package['correlation'] or '(none recorded)'}")

    if not package["evidence"]:
        print("  No correlation data was available to search FHIR with - nothing to gather.")
        print()
        return

    for label, item in package["evidence"].items():
        print(f"  [{label}] {item['status']} (match_count={item['match_count']})")
    print()


def main():
    print("Fetching open exceptions from IRIS, then gathering FHIR evidence for each...\n")
    exceptions = fetch_open_exceptions()

    if not exceptions:
        print("No open exceptions found - nothing to gather evidence for.")
        print(
            "To generate one on purpose, (re)send a message designed to fail, e.g. "
            "test-messages/ORU_R01_missing_value.hl7, then re-run this script."
        )
        return

    print(f"Found {len(exceptions)} open exception(s) - gathering FHIR evidence for each...\n")
    packages = asyncio.run(gather_all_evidence(exceptions))
    for package in packages:
        _print_evidence_package(package)


if __name__ == "__main__":
    main()
