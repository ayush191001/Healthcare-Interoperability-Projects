# IHIP Test Messages

Synthetic HL7 v2.5 ADT messages for exercising AD01 (admission), AD03 (discharge) and
AD08 (patient update) end-to-end against the IRIS production and HAPI FHIR
(`https://hapi.fhir.org/baseR4`). No real patient data. Send with
`tools/hl7-sender/Send-HL7.ps1`.

**Send these in order** — A03 and A08 depend on the Patient/Encounter that A01 creates.

| # | File | Scenario | Expected outcome |
|---|------|----------|-------------------|
| 1 | `ADT_A01_valid.hl7` | Admit patient MRN100234 / visit V20261205001 | FHIR `Patient` created (conditional-create on MRN), FHIR `Encounter` created (status `in-progress`), `MessageRegistry` row COMPLETED |
| 2 | `ADT_A01_duplicate.hl7` | Identical MSH-10 (`MSG0001`) resent | `MessageRegistry.ClaimMessage` detects the duplicate on (sending app, facility, control ID) — **no second Patient/Encounter is created**, trace shows "Duplicate A01 ignored" |
| 3 | `ADT_A01_missing_dob.hl7` | Admission with PID-7 (DOB) empty | AD01 validation fails before any FHIR call; `MessageRegistry` row FAILED with "Date of Birth is missing"; an alert is logged to `AlertLog` |
| 4 | `ADT_A08_valid_update.hl7` | Update MRN100234's name to "DOE^JOHNATHAN" | AD08 searches FHIR Patient by MRN, finds exactly one match, PUTs merged resource (name changes, DOB/gender unchanged since A08 only overrides supplied fields) |
| 5 | `ADT_A08_unknown_mrn.hl7` | Update a MRN that was never admitted | FHIR Patient search returns zero matches; AD08 fails with "No FHIR Patient matches this MRN"; `MessageRegistry` row FAILED; alert logged |
| 6 | `ADT_A03_valid_discharge.hl7` | Discharge visit V20261205001 | AD03 searches Encounter by visit number + patient MRN, verifies `Encounter.subject` resolves to the same Patient, confirms status is `in-progress`, then PUTs `status=finished` + `period.end` |
| 7 | `ADT_A03_unknown_visit.hl7` | Discharge a visit number that was never admitted | Encounter search returns zero matches; AD03 fails with "No existing FHIR Encounter matches this Patient and Visit Number"; `MessageRegistry` row FAILED; alert logged |

## Verifying the result

1. **IRIS Message Viewer** (Interoperability > Production Configuration > open `HOSPITAL.NewProduction` > Messages): confirm each message routed to the expected AD01/AD03/AD08 process, and check Visual Trace for the `<trace>` lines above.
2. **MessageRegistry table**: `SELECT * FROM HOSPITAL_NewProduction.MessageRegistry` — one row per distinct (SendingApplication, SendingFacility, MessageControlID), `ProcessingStatus` COMPLETED or FAILED, `AttemptCount`/`ErrorDetails` populated on failure.
3. **AlertLog table**: `SELECT * FROM HOSPITAL_NewProduction.AlertLog` — one row per failed message (scenarios 3, 5, 7 above), each with `SourceConfigName` and the same error text as the trace.
4. **HAPI FHIR directly**:
   - `GET https://hapi.fhir.org/baseR4/Patient?identifier=https://hospital.example/mrn|MRN100234`
   - `GET https://hapi.fhir.org/baseR4/Encounter?identifier=https://hospital.example/visit-number|V20261205001`

## Re-running the whole set

Re-sending 1, 4 or 6 a second time (same MSH-10) is safe: AD01, AD03 and AD08 all call
`MessageRegistry.ClaimMessage` before doing any FHIR work, so a literal resend is rejected
at the registry level ("Duplicate ... ignored" in the trace) rather than re-applying the
same FHIR write. AD03 additionally has its own independent idempotency check inside
`FHIREncounterOperation.DischargeEncounter` — if an Encounter is already `status=finished`
with the identical discharge time, it returns 200 rather than erroring — which matters if
the same discharge is ever resubmitted under a *different* MSH-10.
