# ai-service - Phase 4 (the AI/agent layer)

Everything in `src/` is ObjectScript that runs *inside* IRIS. Everything in this folder is
**plain Python that runs as its own separate process**, next to IRIS but outside it. That's a
deliberate architectural boundary: IRIS owns the production, the message processing, and (later)
the only code path allowed to write to a clinical resource. This folder only ever *reads* - from
IRIS's own structured exception records, and from the FHIR server - and *proposes*.

See `docs/IHIP-ARCHITECTURE.md` ("Future intelligent workflow") for the full six-piece design.
This README covers the two pieces built so far.

## What's here right now

### 0. `src/HOSPITAL/NewProduction/ExceptionAPI.cls` - the REST endpoint on IRIS

A new ObjectScript class (so it goes through your usual `ImportDir`/compile workflow, not this
folder). Originally read-only (`GET /exceptions`, returning every open `IntegrationException`
row as JSON) - added so `exception_agent.py` doesn't need a compiled database driver (see its
docstring for why that was a problem), just plain HTTP+JSON. Now also exposes `GET
/recommendations` and `POST /recommendations` for `recommendation_agent.py` (see piece 5 below) -
that POST route is the one deliberate write in this whole Python-facing API, and it only ever
inserts into the new `IntegrationRecommendation` table (a proposal record), never into FHIR or
anything the BPL productions depend on. See the class's own top-level comment for the full
reasoning.

**One-time setup on the IRIS side**, after compiling it:
1. Management Portal → System Administration → Security → Applications → Web Applications →
   New Web Application.
2. **Name**: `/ihip-api` (must start with `/`; this becomes part of the URL).
3. **Namespace**: your HOSPITAL namespace (same one everything else runs in).
4. **Dispatch class**: `HOSPITAL.NewProduction.ExceptionAPI`.
5. **Enabled**: checked. For **Allowed Authentication Methods**, check **Password** (not
   Unauthenticated - that also needs a separate system-wide security switch enabled before it
   actually works, which isn't worth chasing down when real credentials are simpler and more
   standard anyway).
6. Save.

Test it directly in a browser first, before touching Python at all:
`http://localhost:52773/ihip-api/exceptions` (adjust the port if your install uses a different
one). Your browser should pop up a login prompt - log in with your IRIS username/password (e.g.
`_SYSTEM`) - then show a JSON array (empty `[]` is fine if nothing's failed yet).

### 1. `exception_agent.py` - reads IRIS's own exception records

A plain script that calls the REST endpoint above with `httpx` and prints what comes back.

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
- `IHIP_API_BASE_URL` - matches the Web Application you created for `ExceptionAPI.cls` above,
  e.g. `http://localhost:52773/ihip-api`.
- `IHIP_API_USERNAME` / `IHIP_API_PASSWORD` - a real IRIS login (e.g. `_SYSTEM` + its password).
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
Two ways to try it:

1. **`test_fhir_mcp.py`** (recommended - no extra tooling needed, same Python you already have
   working): a small script that launches `fhir_mcp_server.py` itself as a subprocess, does the
   MCP handshake, lists its tools, then calls each search tool with values taken straight from
   `test-messages/ADT_A01_valid.hl7` / `ORU_R01_valid_labresult.hl7` (MRN100234,
   V20261205001, FIL5001) - so if you've sent those through the pipeline before, you should see
   real, non-empty FHIR Bundles come back.
   ```bash
   python test_fhir_mcp.py
   ```
2. `npx @modelcontextprotocol/inspector python fhir_mcp_server.py` - opens a browser UI where you
   can call each tool by hand. Needs Node.js/npx installed, which this project otherwise doesn't
   depend on, so it's the fallback, not the first thing to reach for.

**Important:** `requirements.txt` pins `mcp<2`. `pip install mcp` on its own installs the 2.x
line by default (as of late 2026), which renamed `FastMCP` to `MCPServer` (new import path) and
several client-side attribute names (`isError` -> `is_error`, etc). Both `fhir_mcp_server.py`
and `test_fhir_mcp.py` are written against the 1.x API - if you ever `pip install mcp` without
`-r requirements.txt`, you'll pull the incompatible 2.x line and both will fail with an
`ModuleNotFoundError` pointing at this exact issue.

### 3. `evidence_gatherer.py` - wires the Exception Agent to the FHIR Agent

The first piece that connects the two read-only agents above. For every open exception, it
parses `correlationContext` (JSON built by each BP's catchall - see `IntegrationException.cls`)
and calls whichever FHIR Agent search tools make sense for whatever identifiers are actually
present: patient MRN -> `search_patient_by_mrn`, visit number + MRN -> `search_encounter_by_visit`,
filler order number -> `search_service_request_by_order`. It deliberately does *not* call a tool
when the correlation data it needs is missing - an AD01 exception carries no correlation at all,
so it gets an empty evidence set rather than a batch of pointless empty searches.

Still does no AI/LLM reasoning - it only assembles and prints an "evidence package" (the
exception + what FHIR currently shows) so a human can check the assembly logic is sound before
anything is layered on top. Still entirely read-only: every call, on both the IRIS and FHIR
sides, is a GET.

One safety-relevant detail: a FHIR search result is classified three ways, not two - `FOUND`,
`NOT_FOUND`, or `ERROR` (the search itself failed - network issue, FHIR server down, etc).
`ERROR` is never collapsed into `NOT_FOUND`, because an AI recommendation step must never
conclude "this patient doesn't exist" when the real situation was "the FHIR server didn't
answer."

```bash
python evidence_gatherer.py
```
Opens one FHIR Agent subprocess and reuses the same MCP session across every exception (not one
subprocess per exception - the handshake has real overhead).

### 4. `recommendation_agent.py` - the AI recommendation step (LLM call stubbed)

Takes an evidence package from `evidence_gatherer.py` and produces a structured recommendation:
`proposed_action`, `confidence` (0-1), `evidence_cited`, `reasoning`, and
`requires_human_approval` (always `True` - see below). No Anthropic API key is configured yet, so
`call_llm_stub()` is a deliberate stand-in: a small rule-based function matching on `reasonCode`
and the evidence's FOUND/NOT_FOUND/ERROR statuses, built to mimic what a real LLM call would
conclude from the same inputs. It's intentionally not clever - the point right now is proving the
*shape* of a recommendation (and that it actually cites real evidence) against real exceptions,
before adding the complexity of a live model call on top. Swapping in a real
`anthropic.Anthropic().messages.create(...)` call later means rewriting the inside of
`call_llm_stub()` only - nothing else in the file, or anything downstream of it, needs to change.

**Non-negotiable safety property**: `requires_human_approval` is hardcoded `True` on every
recommendation this produces, stubbed or (eventually) real. Nothing in this file writes to FHIR
or any clinical resource - it only proposes. No confidence score, however high, ever skips the
human-approval step (not yet built - see below).

Deliberately kept out of your `.env` until you choose to use it: if you ever add
`ANTHROPIC_API_KEY`, this project will **not** start spending it on its own - `call_llm_stub()`
stays a stub until you explicitly ask for the real version to be wired in.

```bash
python recommendation_agent.py
```
Runs the whole pipeline so far end to end: fetch open exceptions -> gather FHIR evidence for
each -> generate a (stubbed) recommendation for each -> persist it to IRIS -> print all of it.

### 5. `IntegrationRecommendation` - where recommendations are persisted

`src/HOSPITAL/NewProduction/IntegrationRecommendation.cls` is a new persistent class, the same
safe additive pattern as `IntegrationException` (Phase 3) - a new table, no BPL changes. One row
per recommendation: `ExceptionID` (links back to the `IntegrationException` it was generated
for), `ProposedAction`, `Confidence`, `EvidenceCited`, `Reasoning`, `GeneratedBy` (which
model/stub produced it), `RequiresHumanApproval` (always `1`), and an `ApprovalStatus` lifecycle
(`PENDING`/`APPROVED`/`REJECTED`) that the not-yet-built human-approval step will be the only
thing allowed to change.

`ExceptionAPI.cls` gained two routes for this: `GET /recommendations` (optionally
`?status=PENDING`) and `POST /recommendations`, which `recommendation_agent.py` now calls
automatically via `persist_recommendation()` after generating each recommendation. A failed POST
(IRIS unreachable, wrong credentials, etc.) is reported inline (`Persisted to
IntegrationRecommendation: NO - ...`) but doesn't stop the run - you still see every
recommendation printed either way.

**One-time setup**: recompile `IntegrationRecommendation.cls` and `ExceptionAPI.cls` in your
HOSPITAL namespace (same `ImportDir` workflow as everything else). No change needed to the Web
Application you already created - the new routes are on the same dispatch class.

### 6. `approval_cli.py` - where a human actually decides something

A plain terminal loop - the first (and, until the React dashboard exists, only) place in this
project a human acts on a recommendation. Lists every `PENDING` recommendation via `GET
/recommendations?status=PENDING`, then for each one lets you `[a]pprove`, `[r]eject`, `[s]kip`,
or `[q]uit` (quit leaves everything you haven't reached still `PENDING`). Approving or rejecting
asks for your name (always required, for the audit trail) and a note (required when rejecting -
you should always be able to say why; optional when approving).

```bash
python approval_cli.py
```

Decisions are saved via the new `PUT /recommendations/:id` route, which calls
`IntegrationRecommendation.RecordDecision()` on the IRIS side. Two guards live there, not in this
script, so they hold no matter what calls the route later: `approvalStatus` must be exactly
`APPROVED` or `REJECTED`, and a recommendation that isn't currently `PENDING` refuses the update
outright rather than silently overwriting an earlier decision - two people (or one person running
this twice) can never clobber each other's review.

**Approving only records the decision.** Nothing in this project yet acts on an `APPROVED`
recommendation - that's the next, separate, more carefully designed piece below.

## What's deliberately not built yet

The next steps, in order:
1. The controlled IRIS execution step - the only piece allowed to write, and only after
   approval, and only after re-validating the resource hasn't changed since the proposal was
   made. This is the most safety-critical piece of the whole platform and deserves its own
   careful design pass once everything upstream of it is proven.
2. The React dashboard, replacing `approval_cli.py`'s terminal loop with something a non-engineer
   can use.
3. Replacing `call_llm_stub()` with a real Anthropic API call - staying stubbed for now by
   choice, not because it's blocked on a missing key.
