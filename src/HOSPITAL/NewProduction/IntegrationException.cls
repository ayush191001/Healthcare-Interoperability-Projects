/// Phase 3: structured, classified exception record.
///
/// Why this exists alongside AlertLog/MessageRegistry.ErrorDetails (both already working):
/// those two give you "something failed" as free text - fine for a human skimming the Ens.Alert
/// feed, but not enough for the future AI Exception Agent (docs/IHIP-ARCHITECTURE.md, "Future
/// intelligent workflow") to triage automatically. An agent needs queryable, structured fields:
/// which kind of failure (ReasonCode), how serious a class of problem it is (Category), and the
/// business identifiers involved (CorrelationContext) - without re-parsing HL7 or free text.
///
/// This class is purely additive: it does not replace AlertLog or MessageRegistry.FailMessage,
/// both of which keep doing exactly what they did before. Every BP's existing fault handler now
/// also calls RaiseException() below, in addition to (not instead of) its existing FailMessage
/// and <alert> calls. One IntegrationException row is linked back to its MessageRegistry row via
/// RegistryID, so you can always join the two.
Class HOSPITAL.NewProduction.IntegrationException Extends %Persistent
{

/// The business process that raised this exception, e.g. HOSPITAL.NewProduction.AD03.
Property SourceConfigName As %String(MAXLEN = 128);

/// Foreign-key-by-convention back to MessageRegistry.%Id() for the inbound message that
/// triggered this failure. Join the two tables on this to get sending application/facility
/// and the full processing lifecycle (RECEIVED/PROCESSING/COMPLETED/FAILED) for free.
Property RegistryID As %String(MAXLEN = 32);

/// HL7 MSH-10, duplicated here (not just reachable via RegistryID) so you can filter
/// IntegrationException directly by control ID without a join.
Property MessageControlID As %String(MAXLEN = 128);

/// HL7 MSH-9, e.g. "ADT^A03" or "ORU^R01".
Property MessageType As %String(MAXLEN = 32);

/// Machine-readable failure reason. Today every call site passes "UNKNOWN_ERROR" (the
/// generic catchall genuinely doesn't know more than "something in the Try failed") - this is
/// the deliberate, minimal first step. The architecture doc's richer reason codes
/// (ENCOUNTER_NOT_FOUND, MULTIPLE_ENCOUNTERS_FOUND, PATIENT_ENCOUNTER_MISMATCH, and so on) get
/// wired in next, at the exact point in AD03/AD08/OR01 where each specific condition is
/// already deterministically detected - that is a separate, smaller follow-up change, kept
/// out of this commit on purpose so this foundation class compiles and is provably correct
/// before anything depends on it.
Property ReasonCode As %String(MAXLEN = 40) [ InitialExpression = "UNKNOWN_ERROR" ];

/// Coarse bucket derived from ReasonCode by ClassifyCategory() below - lets a future dashboard
/// or AI agent group "the FHIR server was briefly down" (REMOTE_FAILURE, often transient, worth
/// auto-retrying) separately from "the HL7 data itself doesn't resolve to one patient"
/// (DATA_QUALITY, needs a human to look at the source data) separately from "something broke in
/// our own code" (SYSTEM_ERROR, needs an engineer, not a retry).
Property Category As %String(MAXLEN = 20) [ InitialExpression = "SYSTEM_ERROR" ];

/// The underlying %Status error text (same text AlertLog.AlertText already carries) - kept
/// here too so IntegrationException is a complete, self-contained record on its own.
Property ErrorText As %String(MAXLEN = 4000);

/// JSON blob of whatever business identifiers were known at the point of failure (patient
/// identifier, visit number, filler order number, and so on - whichever apply to the message
/// type). This is what lets a future FHIR Agent go investigate the right resource without
/// re-parsing the original HL7 message.
Property CorrelationContext As %String(MAXLEN = 2000);

/// ISO 8601 timestamp recorded when the exception is raised.
Property RaisedAt As %String(MAXLEN = 32);

/// Human review lifecycle, same vocabulary as AlertLog.ReviewStatus plus the two states a
/// future human-approval workflow needs: NEW, ACKNOWLEDGED, IN_PROGRESS, RESOLVED, DISMISSED.
Property ReviewStatus As %String(MAXLEN = 20) [ InitialExpression = "NEW" ];

/// Free-text note an engineer (or, later, an approved AI recommendation) attaches when
/// resolving this exception. Empty until then.
Property ResolutionNotes As %String(MAXLEN = 4000);

/// ISO 8601 timestamp recorded when ReviewStatus moves to RESOLVED or DISMISSED.
Property ResolvedAt As %String(MAXLEN = 32);

/// Lets a dashboard query "all open exceptions for this business process" efficiently.
Index BySourceAndStatus On (SourceConfigName, ReviewStatus);

/// Lets a dashboard or investigation jump straight from one MessageRegistry row to every
/// exception raised against it (normally one, but a message that's reprocessed after a fix
/// could have more than one across attempts).
Index ByRegistryID On (RegistryID);

/// Maps a reason code to its coarse bucket. Unrecognized/empty codes fall through to
/// SYSTEM_ERROR - the safest default, since it's the bucket a human should look at first
/// rather than one that might get silently auto-retried or deprioritized.
ClassMethod ClassifyCategory(pReasonCode As %String) As %String
{
    If (pReasonCode = "ENCOUNTER_NOT_FOUND") || (pReasonCode = "MULTIPLE_ENCOUNTERS_FOUND") || (pReasonCode = "PATIENT_ENCOUNTER_MISMATCH") || (pReasonCode = "PATIENT_NOT_FOUND") || (pReasonCode = "MULTIPLE_PATIENTS_FOUND") || (pReasonCode = "VALIDATION_ERROR") || (pReasonCode = "PARSE_ERROR") {
        Quit "DATA_QUALITY"
    }
    If (pReasonCode = "FHIR_REMOTE_FAILURE") || (pReasonCode = "TRANSPORT_ERROR") {
        Quit "REMOTE_FAILURE"
    }
    Quit "SYSTEM_ERROR"
}

/// Best-effort reason-code classification by matching fragments of this production's own
/// "Quit $$$ERROR(...)" text (from FHIREncounterOperation, FHIRPatientOperation, OR01, and so
/// on). This is a pragmatic first step, not a substitute for a real reason-code channel passed
/// explicitly from each operation through its Response message - threading that through the
/// BPL <call>/<response> wiring is a separate, larger follow-up noted in
/// docs/IHIP-ARCHITECTURE.md. Matching is first-fragment-wins; unmatched text (including a
/// genuine ObjectScript runtime error with no recognizable fragment, like last round's
/// <foreach> bug) correctly falls through to "UNKNOWN_ERROR" rather than being guessed at.
ClassMethod ClassifyReasonFromText(pErrorText As %String) As %String
{
    If pErrorText ["No existing FHIR Encounter matches" Quit "ENCOUNTER_NOT_FOUND"
    If pErrorText ["Multiple FHIR Encounters match" Quit "MULTIPLE_ENCOUNTERS_FOUND"
    If pErrorText ["does not match the Patient resolved" Quit "PATIENT_ENCOUNTER_MISMATCH"
    If pErrorText ["No FHIR Patient matches" Quit "PATIENT_NOT_FOUND"
    If pErrorText ["Multiple FHIR Patients match" Quit "MULTIPLE_PATIENTS_FOUND"
    If pErrorText ["Only an in-progress Encounter" Quit "VALIDATION_ERROR"
    If pErrorText ["already finished with different discharge" Quit "VALIDATION_ERROR"
    If pErrorText ["search failed: HTTP" Quit "FHIR_REMOTE_FAILURE"
    If pErrorText ["POST failed: HTTP" Quit "FHIR_REMOTE_FAILURE"
    If pErrorText ["PUT failed: HTTP" Quit "FHIR_REMOTE_FAILURE"
    If pErrorText ["Could not resolve" Quit "FHIR_REMOTE_FAILURE"
    If pErrorText ["is missing" Quit "PARSE_ERROR"
    If pErrorText ["Invalid " Quit "PARSE_ERROR"
    If pErrorText ["Expected ADT" Quit "PARSE_ERROR"
    If pErrorText ["Expected ORU" Quit "PARSE_ERROR"
    Quit "UNKNOWN_ERROR"
}

/// Raise (persist) one structured exception record. Deliberately tolerant: a problem writing
/// this record must never mask or replace the original processing failure, so every BP's fault
/// handler calls this for its side effect only and keeps using the original %Status (from
/// %LastError) for its own "status = tError" / FailMessage() behavior, which is unchanged.
ClassMethod RaiseException(pSourceConfigName As %String, pRegistryID As %String, pMessageControlID As %String, pMessageType As %String, pReasonCode As %String, pErrorText As %String, pCorrelationContext As %String = "") As %Status
{
    Set tException = ..%New()
    Set tException.SourceConfigName = pSourceConfigName
    Set tException.RegistryID = pRegistryID
    Set tException.MessageControlID = pMessageControlID
    Set tException.MessageType = pMessageType
    Set tException.ReasonCode = $SELECT(pReasonCode '= "":pReasonCode, 1:"UNKNOWN_ERROR")
    Set tException.Category = ..ClassifyCategory(tException.ReasonCode)
    Set tException.ErrorText = $EXTRACT(pErrorText,1,4000)
    Set tException.CorrelationContext = $EXTRACT(pCorrelationContext,1,2000)
    Set tException.RaisedAt = $REPLACE($ZDATETIME($HOROLOG,3,1)," ","T")
    Quit tException.%Save()
}

Storage Default
{
<Type>%Storage.Persistent</Type>
}

}
