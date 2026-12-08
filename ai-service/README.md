# ai-service - Phase 4 (the AI/agent layer)

Everything in `src/` is ObjectScript that runs *inside* IRIS. Everything in this folder is
**plain Python that runs as its own separate process**, next to IRIS but outside it. That's a
deliberate architectural boundary: IRIS owns the production, the message processing, and (later)
the only code path allowed to write to a clinical resource. This folder only ever *reads* - from
IRIS's own structured exception records, and from the FHIR server - and *proposes*.

See `docs/IHIP-ARCHITECTURE.md` ("Future intelligent workflow") for the full six-piece design.
This README covers the two pieces built so far.

## What's here right now

### 1. `exception_agent.py` - reads IRIS's own exception records

A plain script. Connects to IRIS using InterSystems' official Native API for Python (a DB-API
driver - standard `cursor()` / `execute()` / `fetchall()`, just like any other SQL database from
Python), reads every open (`ReviewStatus='NEW'`) row from `HOSPITAL_NewProduction.IntegrationException`
(the table Phase 3 built), and prints it.

This does **no FHIR lookups and no AI yet** - it exists to prove, on its own, that Python can
read what IRIS knows about failures. Confirm this works before anything else is built on it.

### 2. `fhir_mcp_server.py` - the "FHIR Agent", a real MCP server

Exposes four read-only tools over the Model Context Protocol (MCP) - the same protocol Claude
itself uses to call tools:
- `search_patient_by_mrn(mrn)`
- `search_encounter_by_visit(visit_number, patient_mrn)`
- `search_service_request_by_order(filler_order_number)`
- `get_resource_by_reference(reference)`

Every one of them is a GET against the public HAPI FHIR test server, using the exact same
identifier systems (`https://hospital.example/mrn`, `.../visit-number`, `.../filler-order-number`)
your ObjectScript operations already use. **There is no write tool in this file, on purpose** -
see the module docstring at the top of `fhir_mcp_server.py` for why that's a real safety
property, not just a convention.

## Setup

```bash
cd ai-service
pip install -r requirements.txt
cp .env.example .env
```

Then edit `.env`:
- `IRIS_NAMESPACE` - open the Management Portal, look at the namespace selector in the
  top-left corner while viewing the HOSPITAL.NewProduction production; copy that name exactly.
- `IRIS_USERNAME` / `IRIS_PASSWORD` - credentials for a user that can `SELECT` from
  `HOSPITAL_NewProduction.IntegrationException`. `_SYSTEM` is fine for this learning project.
- `IRIS_PORT` - the IRIS **superserver** port, not the web server port. Usually `1972`.
- `FHIR_BASE_URL` - leave as-is unless you've changed where the rest of the project points.

`.env` is already in the repo's `.gitignore` - never commit it.

## Running and testing each piece independently

**Exception Agent:**
```bash
python exception_agent.py
```
If you see "No open exceptions found", trigger one first - resend
`test-messages/ORU_R01_missing_value.hl7` or any other scenario designed to fail, then re-run.

**FHIR Agent (MCP server):** it speaks MCP over stdio, so it isn't something you "curl" directly.
Easiest way to try it without building a client first:
```bash
npx @modelcontextprotocol/inspector python fhir_mcp_server.py
```
This opens a browser UI where you can call each tool by hand (e.g. `search_patient_by_mrn` with
an MRN you know exists in HAPI from earlier testing) and see the raw result.

## What's deliberately not built yet

These two pieces are not wired to each other yet, and there's no AI in the loop yet. The next
steps, in order:
1. Wire the Exception Agent to call the FHIR Agent's tools, using each exception's
   `CorrelationContext` (patient MRN, visit number, etc.) to gather the actual current FHIR
   state related to a failure - "evidence gathering."
2. Add the AI recommendation step: send the exception + gathered evidence to an LLM, get back a
   proposed fix with a confidence score and the evidence it cites. Built first with the LLM call
   stubbed/mocked (no API key required yet), so the rest of the pipeline is provable before any
   real model call is wired in.
3. A new `IntegrationRecommendation` IRIS class (same safe, additive pattern as
   `IntegrationException` - a new persistent class, no BPL changes) to store proposals so the
   audit trail stays in one system of record.
4. A human-approval step (starts as a simple CLI, becomes the React dashboard later).
5. The controlled IRIS execution step - the only piece allowed to write, and only after
   approval, and only after re-validating the resource hasn't changed since the proposal was
   made. This is the most safety-critical piece of the whole platform and deserves its own
   careful design pass once everything upstream of it is proven.
