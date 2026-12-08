"""Exception Agent - Phase 4, step 1.

What this proves on its own, before anything else in Phase 4 is wired in: that a plain Python
process can read the structured failure records Phase 3 built
(HOSPITAL_NewProduction.IntegrationException).

Originally this connected straight to IRIS with InterSystems' Native API for Python (a compiled
DB-API driver). That approach is on hold: the driver ships compiled binary code, and a brand-new
Python release doesn't get a compatible build until some time after it's released - a timing
problem with any compiled database driver, not specific to that one package. Rather than pin
this project to an older Python just to work around it, this reads the same data over plain
HTTP+JSON instead, from the small read-only REST endpoint added in
src/HOSPITAL/NewProduction/ExceptionAPI.cls. `httpx` has no compiled parts at all, so it's
unaffected by how new the installed Python is.

This is deliberately NOT yet an "agent" in the AI sense. It does no FHIR lookups and no LLM
calls. It is the first slice of Phase 4: read real data out of IRIS into Python, and print it in
a form a human (or later, an LLM) can actually use. Confirm this connects and reads correctly
before building anything else on top of it - the same incremental-validation discipline that
got Phase 2/3 working.

One-time IRIS-side setup needed before this will work (see ai-service/README.md for the full
walkthrough): compile ExceptionAPI.cls, then create a Web Application in the Management Portal
pointing at it.

Run it with:
    cd ai-service
    pip install -r requirements.txt
    cp .env.example .env        # then edit .env with your real API base URL
    python exception_agent.py
"""

import os
import sys

import httpx
from dotenv import load_dotenv

load_dotenv()


def fetch_open_exceptions():
    """Call the IRIS-side ExceptionAPI REST endpoint and return the parsed JSON list. This is
    the exact same SELECT exception_agent.py would have run itself over a direct DB connection -
    it's just reached over HTTP now instead.

    Uses HTTP Basic Auth (a real IRIS username/password) rather than relying on IRIS's
    "Unauthenticated" web-application setting, which also needs a separate system-wide security
    switch enabled before it actually works - not something to go flip without being certain of
    the exact menu wording for your IRIS version. A real username/password is the more standard,
    more predictable choice anyway for a service account reading data."""
    base_url = os.environ.get("IHIP_API_BASE_URL", "http://localhost:52773/ihip-api")
    username = os.environ.get("IHIP_API_USERNAME", "")
    password = os.environ.get("IHIP_API_PASSWORD", "")
    url = f"{base_url.rstrip('/')}/exceptions"

    try:
        response = httpx.get(url, auth=(username, password), timeout=15.0)
    except httpx.RequestError as exc:
        print(f"Could not reach the IRIS REST API at {url}: {exc}")
        print(
            "Check: is IRIS running? Is IHIP_API_BASE_URL in .env correct (host, port, and the "
            "web application path you created)? See ai-service/README.md for how to set up the "
            "Web Application in the Management Portal."
        )
        sys.exit(1)

    if response.status_code != 200:
        print(f"IRIS REST API returned HTTP {response.status_code}: {response.text[:500]}")
        print(
            "If this is 404, double check the Web Application's path and dispatch class "
            "(HOSPITAL.NewProduction.ExceptionAPI) in the Management Portal. If it's 401/403, "
            "check IHIP_API_USERNAME/IHIP_API_PASSWORD in .env and that the Web Application's "
            "Allowed Authentication Methods includes 'Password'."
        )
        sys.exit(1)

    try:
        return response.json()
    except ValueError:
        print(f"Response wasn't valid JSON: {response.text[:500]}")
        sys.exit(1)


def main():
    print("Fetching open (ReviewStatus='NEW') IntegrationException rows from IRIS...\n")
    exceptions = fetch_open_exceptions()

    if not exceptions:
        print("No open exceptions found.")
        print(
            "That's either good news, or it means nothing has failed yet. To generate one on "
            "purpose, (re)send a message that's designed to fail, e.g. "
            "test-messages/ORU_R01_missing_value.hl7, then re-run this script."
        )
        return

    print(f"Found {len(exceptions)} open exception(s):\n")
    for row in exceptions:
        print(f"--- IntegrationException #{row['id']} ---")
        print(f"  Source:       {row['sourceConfigName']}")
        print(f"  Message type: {row['messageType']}  (control ID: {row['messageControlID']})")
        print(f"  Reason:       {row['reasonCode']}  [{row['category']}]")
        print(f"  Raised at:    {row['raisedAt']}")
        print(f"  Correlation:  {row['correlationContext']}")
        error_text = row.get("errorText") or ""
        print(f"  Error:        {error_text[:200]}")
        print()


if __name__ == "__main__":
    main()
