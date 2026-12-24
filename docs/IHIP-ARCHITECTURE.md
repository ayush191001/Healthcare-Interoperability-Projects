# IHIP — Intelligent Healthcare Interoperability Platform

## Purpose

Extend the existing InterSystems IRIS healthcare integration project into an intelligent, auditable interoperability platform. The first vertical slice was ADT A03 discharge processing with deterministic FHIR lookup/update and a structured exception record that can later be investigated by AI agents; that slice is now implemented, alongside A08. See "Current status" below for what is implemented versus still planned.

## Existing repository foundation

- IRIS production: `HOSPITAL.NewProduction`
- HL7 ingress: `ADT_TCP_Service` (MLLP, TCP 2575)
- Routing: `MsgRouter` and `HOSPITAL.NewProduction.RoutingRule` (routes by `docName`: ADT_A01 → AD01, ADT_A03 → AD03, ADT_A08 → AD08)
- ADT processes: `HOSPITAL.NewProduction.AD01` (admission), `AD03` (discharge), `AD08` (patient demographic update)
- FHIR Patient operation: `FHIRPatientOperation` (create via conditional-create; update via `UpdatePatient` for A08)
- FHIR Encounter operation: `FHIREncounterOperation` (create via conditional-create; discharge-update via `DischargeEncounter` for A03)
- Patient, Encounter and Discharge request/response messages under `src/HOSPITAL/NewProduction`
- `MessageRegistry` (`%Persistent`): claims every inbound message by (sending application, sending facility, MSH-10) before any FHIR work is attempted, so a literal resend is rejected rather than re-applied. Used by AD01, AD03, AD08 and OR01.
- `AlertLog` (`%Persistent`) + `AlertLogOperation` + `AlertRule`: every BPL fault handler raises an `<alert>`, which the production's `Ens.Alert` routing engine sends to `AlertLogOperation`, which persists it. This remains the simple, free-text audit trail; see `IntegrationException` below (Phase 3) for the structured version.
- **(Phase 3) `IntegrationException`** (`%Persistent`): a structured, queryable exception record raised alongside (not instead of) `AlertLog`/`MessageRegistry.FailMessage` from every BP's fault handler (AD01, AD03, AD08, OR01). Carries a machine-readable `ReasonCode`, a coarse `Category` (`DATA_QUALITY` / `REMOTE_FAILURE` / `SYSTEM_ERROR`) derived from it, a `CorrelationContext` JSON blob of whatever business identifiers were known at the point of failure, and a `ReviewStatus` lifecycle (`NEW`/`ACKNOWLEDGED`/`IN_PROGRESS`/`RESOLVED`/`DISMISSED`) for the future human-approval workflow. Every call site currently passes `ReasonCode="UNKNOWN_ERROR"` — deliberately, as a first step; wiring the specific reason codes already named in "Target A03 workflow" below (`ENCOUNTER_NOT_FOUND`, `MULTIPLE_ENCOUNTERS_FOUND`, `PATIENT_ENCOUNTER_MISMATCH`, …) in at each BP's actual validation branch is a smaller, separate follow-up.

The Encounter operation performs POST/conditional-create for admission and a separate search-verify-update path for discharge; it does not create a duplicate Encounter on discharge.

## Current status (as of this branch)

**Implemented and wired into the production:**
- A01 admission → FHIR Patient create → FHIR Encounter create, with registry-based idempotency and fault handling.
- A08 patient update → FHIR Patient search by MRN → verify exactly one match → merge supplied fields only → version-aware PUT, with registry-based idempotency and fault handling.
- A03 discharge → FHIR Encounter search by visit number + patient MRN → verify Encounter.subject resolves to the correct Patient → verify Encounter is `in-progress` → PUT `status=finished` + `period.end`, with registry-based idempotency, its own discharge-time idempotency check, and fault handling.
- **(Phase 2) ORU R01 lab results** → OR01 builds and posts a FHIR `ServiceRequest` (from OBR), one `Observation` per OBX segment (looped via a `<while>` + context-tracked index — see note below), then a `DiagnosticReport` tying them together (`basedOn` the ServiceRequest, `result[]` the Observations) — all three via conditional-create, with registry-based idempotency and fault handling. `Patient`/`Encounter` are referenced by **logical identifier** (`{"identifier":{"system":...,"value":...}}`), not by a literal FHIR id — no search step needed, unlike A03/A08, because OR01 only ever creates new resources, it never updates one it must first find. **Confirmed working end-to-end against the real IRIS instance**, including the duplicate-detection path.
  - Implementation note: the OBX loop was originally written with BPL's `<foreach property="..." key="k">` activity. It compiled cleanly but crashed at runtime (`<UNDEFINED>...*k`) — `k` is not a plain ObjectScript local reachable from a nested `<code>` activity's CDATA the way it first appeared. It was replaced with `<while condition='context.ObxIndex &lt; context.ObxRecords.Count()'>` driven by a `%Integer` context property (`ObxIndex`), which uses the same `context.property` referencing style already proven correct by the `IsDuplicate` check. Lesson for later BPL work: prefer `<while>` + a context index over `<foreach>` for anything beyond the simplest cases, since its behavior with nested activities is less predictable than `<if>`/`<while>`.
- All failure paths persist a durable `AlertLog` row in addition to the `MessageRegistry` FAILED status.
- **(Phase 2) Hardened HTTP retry**: `FHIRRetryUtils.SendWithRetry` wraps the three new Phase 2 operations (ServiceRequest/Observation/DiagnosticReport) and retries a transient failure (transport-level error, or HTTP 429/502/503/504) up to 3 attempts with exponential backoff (1s/2s/4s). Safe only because every wrapped call is a conditional-create. The original A01/A03/A08 operations are unchanged — they still send once — since retrofitting working code wasn't needed for this phase; it's a natural later cleanup.
- **(Phase 3) Structured exception classification**: `IntegrationException` (see above) is now raised from every BP's fault handler (AD01, AD03, AD08, OR01), alongside the existing `AlertLog`/`MessageRegistry.FailMessage` calls.
- **(Phase 3) Reason-code classification**: `IntegrationException.ClassifyReasonFromText` matches known error-text fragments already produced by `FHIREncounterOperation`/`FHIRPatientOperation`/OR01's own `Quit $$$ERROR(...)` calls (e.g. "No existing FHIR Encounter matches" → `ENCOUNTER_NOT_FOUND`, "Multiple FHIR Patients match" → `MULTIPLE_PATIENTS_FOUND`) and derives `ReasonCode`/`Category` from that instead of a blanket `"UNKNOWN_ERROR"`. This is a pragmatic first step — text-matching is brittle if error messages are reworded later — not the final design. A genuine unexpected error with no matching fragment (like the `<foreach>` runtime bug from the previous phase) correctly falls through to `UNKNOWN_ERROR` rather than being misclassified.
- Synthetic test messages and expected outcomes: `test-messages/README.md`.

- **(Phase 4, started) `ExceptionAPI`** (`%CSP.REST`): one read-only route, `GET /exceptions`, returning open `IntegrationException` rows as JSON. Exists so the Python `ai-service/` layer can read IRIS data over plain HTTP+JSON instead of a compiled database driver — a brand-new Python release doesn't have a compatible driver build for some time after release, which is a timing problem with any compiled driver, not a one-off. No write route exists in this class.
- **(Phase 4, started) `ai-service/`** — a separate Python process, outside IRIS, that only ever reads and proposes (see `ai-service/README.md`). Two pieces so far, not yet wired to each other: `exception_agent.py` reads `IntegrationException` rows via the `ExceptionAPI` REST endpoint above; `fhir_mcp_server.py` is a real MCP server exposing four **read-only** FHIR search tools using the same identifier systems as the ObjectScript operations. Neither has a write path — the only component ever allowed to write to a clinical resource is the not-yet-built IRIS execution step, gated on human approval.
- **(Phase 4, bugfix) Fault-handler scope gap**: discovered while testing the Exception Agent against a real parse failure (`ORU_R01_missing_value.hl7` → "OBX segment 2 is missing OBX-5 Observation Value") — the message reached OR01 and errored (confirmed in Visual Trace), yet both `AlertLog` and `IntegrationException` stayed empty. Root cause: in all four BPs (AD01, AD03, AD08, OR01), the initial `<code name="ParseAndValidate...">` activity ran in the *outer* `<sequence>`, before the `<if>`/duplicate-check that contained the only `<scope>`/`<faulthandlers>` in the process. A `<faulthandlers>` block only catches errors from activities that are its *siblings* inside the same `<scope>` — it does not reach back to cover activities that already ran before that scope was entered. So any failure during the initial HL7 parse/validate step (the most common place for a malformed message to fail) terminated the process via the framework-level `<Ens>ErrBPTerminated` with zero application-level logging: no `MessageRegistry.FailMessage`, no `IntegrationException` row, no `<trace>`, no `<alert>` — only visible in the Event Log/Visual Trace. Fixed by moving `<scope>`/`<faulthandlers>` to wrap the BP's entire top-level `<sequence>` (parse step included) in all four files, rather than just the post-duplicate-check portion. One consequence to know: when a failure happens before `ClaimMessage` runs, `context.RegistryID`/`MessageControlID`/other parsed fields are still empty — `MessageRegistry.FailMessage("")` is a safe no-op in that case, but `IntegrationException.RaiseException` still records the row (with those fields blank), which is the whole point of the fix: something durable and queryable now exists for every failure, not just the ones that happen after parsing succeeds.

- **(Phase 4) `evidence_gatherer.py`**: wires the Exception Agent to the FHIR Agent. For each open `IntegrationException`, parses `CorrelationContext` and calls whichever FHIR Agent search tools fit the identifiers actually present (patient MRN, visit number, filler order number), skipping tools whose required identifier is missing. Classifies each search three ways - `FOUND` / `NOT_FOUND` / `ERROR` - rather than collapsing a FHIR-server failure into "not found", since an AI recommendation step must never treat "couldn't reach FHIR" as "resource doesn't exist." Still read-only, still prints rather than acts - this is evidence assembly, not a recommendation. Validated end-to-end against a real `ADT_A03_unknown_visit.hl7` failure: correctly returned `patient: FOUND` / `encounter: NOT_FOUND`, matching the live FHIR state.
- **(Phase 4) `recommendation_agent.py`**: the AI recommendation step, with the LLM call itself stubbed (`call_llm_stub`) - staying stubbed by deliberate choice (the user doesn't want paid API usage yet), not because a key is unavailable. Takes an evidence package and returns `proposed_action` / `confidence` / `evidence_cited` / `reasoning` / `requires_human_approval`. The stub pattern-matches on `reasonCode` and evidence status to mimic plausible LLM output against real exceptions, so the recommendation *schema* is proven before a live model call adds its own complexity on top. `requires_human_approval` is hardcoded `True` unconditionally - nothing in this file, now or once a real LLM is wired in, writes to FHIR or any clinical resource, and no confidence score skips the (not yet built) human-approval step.
- **(Phase 4) `IntegrationRecommendation` IRIS class + `ExceptionAPI.cls` persistence routes**: a new persistent class (same safe, additive pattern as `IntegrationException` - no BPL changes) storing one row per recommendation: `ExceptionID`, `ProposedAction`, `Confidence`, `EvidenceCited`, `Reasoning`, `GeneratedBy`, `RequiresHumanApproval` (always `1`), and an `ApprovalStatus` lifecycle (`PENDING`/`APPROVED`/`REJECTED`). `ExceptionAPI.cls` gained `GET /recommendations` and `POST /recommendations` - the latter the one deliberate write route added at that point, still only ever touching this new proposal table, never FHIR or anything the BPL productions depend on. `recommendation_agent.py` now calls the POST route automatically after generating each recommendation, degrading gracefully (reported inline, run continues) if IRIS is unreachable.
- **(Phase 4) `approval_cli.py` + `IntegrationRecommendation.RecordDecision()`**: the first place in this project a human actually decides anything. A plain terminal loop lists every `PENDING` recommendation (`GET /recommendations?status=PENDING`) and lets a person approve, reject, skip, or quit; a decision is saved via a new `PUT /recommendations/:id` route. Two guards live in `RecordDecision()` itself (not the CLI), so they hold for any future caller: `approvalStatus` must be exactly `APPROVED` or `REJECTED`, and a recommendation that isn't currently `PENDING` refuses the update rather than silently overwriting an existing decision - two reviewers (or one running the CLI twice) can never clobber each other's review. Approving only records the decision; nothing here, or anywhere yet in this project, acts on an `APPROVED` row.

**Not yet implemented** (see Phases 3+ in the six-month roadmap):
- A real reason-code channel passed explicitly from each FHIR operation through its Response message and the BPL `<call>`/`<response>` wiring, replacing today's text-matching classification with something that doesn't depend on error-message wording staying stable.
- The controlled, approval-gated IRIS execution step - the only piece ever allowed to write to a clinical resource, and only after a human approval, and only after re-validating the resource hasn't changed since the proposal was made. The most safety-critical piece of the whole platform; deserves its own careful design pass.
- The React dashboard, replacing `approval_cli.py`'s terminal loop.
- Replacing `call_llm_stub()` with a real Anthropic API call, whenever that's wanted (currently a deliberate choice to stay stubbed, not a missing-key limitation).
- Retrying the original A01/A03/A08 FHIR operations (they still send once; only the new Phase 2 operations use `FHIRRetryUtils`).

## Target A03 workflow

1. Receive the ADT A03 HL7 message through the existing production.
2. Parse MSH, PID and PV1, retaining the message control ID and original-message reference.
3. Normalize the patient and visit identifiers according to configured identifier systems.
4. Search FHIR Encounter by the hospital visit identifier.
5. Verify the returned Encounter is linked to the expected Patient.
6. Handle outcomes deterministically:
   - Exactly one verified match: update that Encounter.
   - No match: create a structured exception with reason `ENCOUNTER_NOT_FOUND`.
   - More than one match: create a structured exception with reason `MULTIPLE_ENCOUNTERS_FOUND`.
   - Patient mismatch: create a structured exception with reason `PATIENT_ENCOUNTER_MISMATCH`.
   - Remote FHIR/API failure: create an integration failure record with the HTTP status and correlation information.
7. For a verified unique match, preserve existing Encounter fields and update status to `finished` and `period.end` to the normalized discharge time. Use the resource logical ID and version-aware update where supported.
8. Record outcome and correlation data for monitoring and future investigation.

## Future intelligent workflow

- Exception Agent: retrieve structured exception and relevant integration context.
- FHIR Agent: use narrowly scoped, authorized MCP tools for read/search operations.
- AI recommendation service: produce evidence-linked recommendations with confidence and uncertainty.
- Human approval: authorized engineer approves or rejects any proposed correction.
- IRIS execution: revalidate the resource and execute only an approved, authorized action.
- Dashboard: show original failure, investigation evidence, recommendation, approval, execution and audit trail.

AI agents must not directly commit clinical-resource mutations. Deterministic validation, authorization, approval and IRIS-controlled execution remain mandatory.

## Implementation principles

- Reuse the current production and message patterns where appropriate.
- Keep ADT A01 creation and ADT A03 discharge/update behavior separate.
- Do not update a resource until exactly one Encounter has been identified and its Patient association verified.
- Preserve existing Encounter properties when updating.
- Treat identifiers as FHIR token search values; URL-encode query values correctly.
- Do not assume a FHIR server always returns a `Location` header for every successful response. Parse response bodies and handle HTTP 200/201/204 and version metadata as applicable.
- Store only the minimum necessary PHI in exception/audit records; apply access control and retention rules.
- Never place credentials, tokens or private keys in source control.

## Delivery sequence

1. Confirm current repository/production state and FHIR server behavior.
2. Implement and test A03 parsing and identifier normalization.
3. Implement FHIR Encounter search and exact-match/patient-association checks.
4. Implement safe Encounter update and idempotency.
5. Implement structured exception persistence and correlation.
6. Add Python AI service, agents and MCP tools as separate, secured components.
7. Add human approval, controlled execution and dashboard.
8. Add automated tests, deployment notes and operational documentation.

## Current known environment from repository configuration

- FHIR endpoint host: `hapi.fhir.org`
- FHIR R4 base path: `/baseR4`
- Existing TLS configuration name: `FHIRClientTLS`
- Existing Patient endpoint: `/baseR4/Patient`
- Existing Encounter endpoint: `/baseR4/Encounter`

The public HAPI test server is suitable for development/testing only. Do not use real patient data or treat it as a production clinical endpoint.
