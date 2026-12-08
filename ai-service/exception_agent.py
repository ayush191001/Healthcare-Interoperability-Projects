"""Exception Agent - Phase 4, step 1.

What this proves on its own, before anything else in Phase 4 is wired in: that a plain Python
process running next to IRIS can read the structured failure records Phase 3 built
(HOSPITAL_NewProduction.IntegrationException), using IRIS's own "Native API for Python" to talk
SQL directly over the superserver port - no new REST endpoint needed on the IRIS side, and no
new ObjectScript at all for this step.

This is deliberately NOT yet an "agent" in the AI sense. It does no FHIR lookups and no LLM
calls. It is the first slice of Phase 4: read real data out of IRIS into Python, and print it in
a form a human (or later, an LLM) can actually use. Confirm this connects and reads correctly
before building anything else on top of it - the same incremental-validation discipline that
got Phase 2/3 working.

Run it with:
    cd ai-service
    pip install -r requirements.txt
    cp .env.example .env        # then edit .env with your real IRIS namespace/credentials
    python exception_agent.py
"""

import os
import sys

import iris
from dotenv import load_dotenv

load_dotenv()


def get_connection():
    """Open a DB-API connection to IRIS using the Native API for Python.

    All five values come from ai-service/.env (see .env.example) rather than being hardcoded,
    per this project's own rule: never put credentials in source control.
    """
    host = os.environ.get("IRIS_HOST", "localhost")
    port = int(os.environ.get("IRIS_PORT", "1972"))
    namespace = os.environ.get("IRIS_NAMESPACE", "USER")
    username = os.environ.get("IRIS_USERNAME", "_SYSTEM")
    password = os.environ.get("IRIS_PASSWORD", "")

    return iris.connect(
        hostname=host,
        port=port,
        namespace=namespace,
        username=username,
        password=password,
    )


def fetch_open_exceptions(connection, limit=20):
    """Return every IntegrationException row that hasn't been reviewed yet (ReviewStatus =
    'NEW'), most recent first. This is exactly the SQL you've already been running by hand in
    the IRIS Terminal to check Phase 3 - this just runs it from Python instead, as proof the
    connection works, and as the first real input a future recommendation step will consume."""
    cursor = connection.cursor()
    try:
        cursor.execute(
            """
            SELECT TOP %d ID, SourceConfigName, RegistryID, MessageControlID, MessageType,
                   ReasonCode, Category, ErrorText, CorrelationContext, RaisedAt, ReviewStatus
            FROM HOSPITAL_NewProduction.IntegrationException
            WHERE ReviewStatus = 'NEW'
            ORDER BY ID DESC
            """
            % limit
        )
        columns = [d[0] for d in cursor.description]
        rows = cursor.fetchall()
        return [dict(zip(columns, row)) for row in rows]
    finally:
        cursor.close()


def main():
    print("Connecting to IRIS...")
    try:
        connection = get_connection()
    except Exception as exc:
        print(f"Could not connect to IRIS: {exc}")
        print(
            "Check ai-service/.env - IRIS_HOST / IRIS_PORT / IRIS_NAMESPACE / "
            "IRIS_USERNAME / IRIS_PASSWORD. IRIS_PORT is the *superserver* port "
            "(usually 1972), not the web server port (usually 52773 or 443)."
        )
        sys.exit(1)

    print("Connected. Fetching open (ReviewStatus='NEW') IntegrationException rows...\n")

    try:
        exceptions = fetch_open_exceptions(connection)
    except Exception as exc:
        print(f"Connected to IRIS, but the query failed: {exc}")
        print(
            "Most likely cause: IRIS_NAMESPACE in .env points at a namespace that doesn't "
            "have HOSPITAL.NewProduction.IntegrationException compiled into it. Check the "
            "namespace selector in the top-left of the Management Portal while you're "
            "looking at this production."
        )
        connection.close()
        sys.exit(1)

    if not exceptions:
        print("No open exceptions found.")
        print(
            "That's either good news, or it means nothing has failed yet. To generate one on "
            "purpose, (re)send a message that's designed to fail, e.g. "
            "test-messages/ORU_R01_missing_value.hl7, then re-run this script."
        )
        connection.close()
        return

    print(f"Found {len(exceptions)} open exception(s):\n")
    for row in exceptions:
        print(f"--- IntegrationException #{row['ID']} ---")
        print(f"  Source:       {row['SourceConfigName']}")
        print(f"  Message type: {row['MessageType']}  (control ID: {row['MessageControlID']})")
        print(f"  Reason:       {row['ReasonCode']}  [{row['Category']}]")
        print(f"  Raised at:    {row['RaisedAt']}")
        print(f"  Correlation:  {row['CorrelationContext']}")
        error_text = row["ErrorText"] or ""
        print(f"  Error:        {error_text[:200]}")
        print()

    connection.close()


if __name__ == "__main__":
    main()
