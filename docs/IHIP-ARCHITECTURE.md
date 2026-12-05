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
- `MessageRegistry` (`%Persistent`): claims every inbound message by (sending application, sending facility, MSH-10) before any FHIR work is attempted, so a literal resend is rejected rather than re-applied. Used by AD01, AD03 and AD08.
- `AlertLog` (`%Persistent`) + `AlertLogOperation` + `AlertRule`: every BPL fault handler raises an `<alert>`, which the production's `Ens.Alert` routing engine sends to `AlertLogOperation`, which persists it. This is the audit trail the future Exception Agent (Phase 4) will read from.

The Encounter operation performs POST/conditional-create for admission and a separate search-verify-update path for discharge; it does not create a duplicate Encounter on discharge.

## Current status (as of this branch)

**Implemented and wired into the production:**
- A01 admission → FHIR Patient create → FHIR Encounter create, with registry-based idempotency and fault handling.
- A08 patient update → FHIR Patient search by MRN → verify exactly one match → merge supplied fields only → version-aware PUT, with registry-based idempotency and fault handling.
- A03 discharge → FHIR Encounter search by visit number + patient MRN → verify Encounter.subject resolves to the correct Patient → verify Encounter is `in-progress` → PUT `status=finished` + `period.end`, with registry-based idempotency, its own discharge-time idempotency check, and fault handling.
- **(Phase 2) ORU R01 lab results** → OR01 builds and posts a FHIR `ServiceRequest` (from OBR), one `Observation` per OBX segment (looped via BPL `<foreach>`), then a `DiagnosticReport` tying them together (`basedOn` the ServiceRequest, `result[]` the Observations) — all three via conditional-create, with registry-based idempotency and fault handling. `Patient`/`Encounter` are referenced by **logical identifier** (`{"identifier":{"system":...,"value":...}}`), not by a literal FHIR id — no search step needed, unlike A03/A08, because OR01 only ever creates new resources, it never updates one it must first find.
- All failure paths persist a durable `AlertLog` row in addition to the `MessageRegistry` FAILED status.
- **(Phase 2) Hardened HTTP retry**: `FHIRRetryUtils.SendWithRetry` wraps the three new Phase 2 operations (ServiceRequest/Observation/DiagnosticReport) and retries a transient failure (transport-level error, or HTTP 429/502/503/504) up to 3 attempts with exponential backoff (1s/2s/4s). Safe only because every wrapped call is a conditional-create. The original A01/A03/A08 operations are unchanged — they still send once — since retrofitting working code wasn't needed for this phase; it's a natural later cleanup.
- Synthetic test messages and expected outcomes: `test-messages/README.md`.

**Not yet implemented** (see Phases 3+ in the six-month roadmap):
- A dedicated `IntegrationException` exception-classification layer (today, `AlertLog`/`MessageRegistry.ErrorDetails` serve this role in a simpler form).
- Retrying the original A01/A03/A08 FHIR operations (they still send once; only the new Phase 2 operations use `FHIRRetryUtils`).
- Python AI service, MCP server, human-approval workflow, React dashboard.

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
