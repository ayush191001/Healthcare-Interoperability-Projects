"""Quick sanity-check client for fhir_mcp_server.py (Phase 4, the "FHIR Agent").

This is NOT part of the production pipeline - it's a disposable script whose only job is to
prove the MCP server actually works, without needing Claude Desktop or the Node-based
`@modelcontextprotocol/inspector` (which needs npx/Node.js installed; this script only needs
the same Python environment that already runs exception_agent.py).

What it does, in one sentence: it launches fhir_mcp_server.py itself as a subprocess - talking
to it over stdin/stdout, exactly like a real MCP client (Claude Desktop, or later the Exception
Agent) would - performs the MCP handshake, lists the tools the server advertises, then calls
each read-only search tool with values taken straight from your own test-messages/*.hl7 files
(MRN100234 / visit V20261205001 / filler order FIL5001), which you've already sent through the
real pipeline in earlier phases - so a non-empty Bundle here proves two things at once: the MCP
server works, AND it's finding the exact same FHIR resources your HL7 pipeline created.

Run:
    cd ai-service
    python test_fhir_mcp.py
(On Windows, use the full path to your python.exe if the bare `python` command still isn't
resolving - exactly like you've been doing for exception_agent.py.)
"""

import asyncio
import sys

from mcp import ClientSession, StdioServerParameters
from mcp.client.stdio import stdio_client

# Known-good test values - these are exactly what test-messages/ADT_A01_valid.hl7 and
# test-messages/ORU_R01_valid_labresult.hl7 use, so if you've sent those through the pipeline
# already, these should resolve to real resources on the HAPI test server.
TEST_MRN = "MRN100234"
TEST_VISIT_NUMBER = "V20261205001"
TEST_FILLER_ORDER_NUMBER = "FIL5001"


def _print_tool_result(label: str, result) -> None:
    print(f"--- {label} ---")
    if result.isError:
        print("  (server reported an error)")
    for block in result.content:
        text = getattr(block, "text", None)
        if text is not None:
            # Keep it readable: FHIR Bundles are long, so just print the first ~500 chars.
            print(" ", text[:500], "..." if len(text) > 500 else "")
    print()


async def main() -> None:
    server_params = StdioServerParameters(
        # Launch the server with the exact same Python interpreter running this script -
        # avoids the whole "which python" problem we fought through for exception_agent.py.
        command=sys.executable,
        args=["fhir_mcp_server.py"],
    )

    async with stdio_client(server_params) as (read, write):
        async with ClientSession(read, write) as session:
            # Every MCP session starts with this handshake - the client and server exchange
            # protocol versions and capabilities before anything else can happen.
            await session.initialize()

            tools = await session.list_tools()
            print("Tools the server exposes:")
            for tool in tools.tools:
                first_line = (tool.description or "").strip().splitlines()[0]
                print(f"  - {tool.name}: {first_line}")
            print()

            result = await session.call_tool("search_patient_by_mrn", {"mrn": TEST_MRN})
            _print_tool_result(f"search_patient_by_mrn(mrn='{TEST_MRN}')", result)

            result = await session.call_tool(
                "search_encounter_by_visit",
                {"visit_number": TEST_VISIT_NUMBER, "patient_mrn": TEST_MRN},
            )
            _print_tool_result(
                f"search_encounter_by_visit(visit_number='{TEST_VISIT_NUMBER}', patient_mrn='{TEST_MRN}')",
                result,
            )

            result = await session.call_tool(
                "search_service_request_by_order",
                {"filler_order_number": TEST_FILLER_ORDER_NUMBER},
            )
            _print_tool_result(
                f"search_service_request_by_order(filler_order_number='{TEST_FILLER_ORDER_NUMBER}')",
                result,
            )


if __name__ == "__main__":
    asyncio.run(main())
