/// Phase 4: a structured, queryable record of what the (currently stubbed) AI recommendation
/// step proposed for a given IntegrationException, and what a human eventually decided about it.
///
/// Why this exists: ai-service/recommendation_agent.py can already generate a recommendation
/// (proposed_action, confidence, evidence_cited, reasoning), but until now it only ever printed
/// it to stdout - gone the moment the script exits, invisible to anyone else, and with no place
/// for a human to record a decision. This class gives recommendations the same durable, joinable
/// home IntegrationException gave exceptions in Phase 3: one row per recommendation, linked back
/// to the exception it was generated for via ExceptionID, with its own review lifecycle.
///
/// This class is purely additive, same as IntegrationException was: it changes nothing about how
/// exceptions are raised, nothing about any BPL, and nothing about how FHIR or IRIS clinical data
/// is written. A row here records a *proposal* - it is not itself an action.
///
/// The one safety property that must never change, however this class or recommendation_agent.py
/// evolve: RequiresHumanApproval defaults to 1 (true) and nothing anywhere in this project is
/// permitted to flip it to 0 automatically. The not-yet-built human-approval step is the only
/// thing allowed to move ApprovalStatus away from "PENDING", and the not-yet-built IRIS execution
/// step is the only thing allowed to act on a row where ApprovalStatus = "APPROVED" - and even
/// then only after re-validating the underlying resource hasn't changed since the proposal was
/// made (see docs/IHIP-ARCHITECTURE.md's "Future intelligent workflow" section).
Class HOSPITAL.NewProduction.IntegrationRecommendation Extends %Persistent
{

/// Foreign-key-by-convention back to IntegrationException.%Id() - join on this to get the
/// original error text, reason code, category, and correlation data this recommendation was
/// generated from.
Property ExceptionID As %Integer;

/// Duplicated from the source exception (not just reachable via ExceptionID) so you can filter
/// recommendations by business process directly without a join - same convention
/// IntegrationException.SourceConfigName already established.
Property SourceConfigName As %String(MAXLEN = 128);

/// The recommended action, in plain language - what recommendation_agent.py's call_llm_stub()
/// (or, later, a real LLM) proposed a human do about this exception. Deliberately free text:
/// forcing this into a rigid action-code taxonomy this early would mean guessing a schema
/// before any real recommendation variety exists to design it against.
Property ProposedAction As %String(MAXLEN = 2000);

/// 0.00-1.00. From the stub today, this is a hand-picked plausibility score, not a calibrated
/// probability - treat it as "how much does this pattern match a known case", not "chance this
/// is correct". Worth remembering once a real model is wired in too: an LLM's stated confidence
/// is not automatically well-calibrated either.
Property Confidence As %Numeric(SCALE = 2);

/// JSON array of which evidence_gatherer.py keys (e.g. ["patient","encounter"]) this
/// recommendation actually cited, so a human reviewer - or a later dashboard - can see exactly
/// which gathered evidence the proposal is grounded in, not just trust the Reasoning text.
Property EvidenceCited As %String(MAXLEN = 1000);

/// Free-text explanation of why this action was proposed, referencing the evidence above.
Property Reasoning As %String(MAXLEN = 4000);

/// What produced this recommendation - "rule_based_stub_v1" today; a real model name/version
/// (e.g. "claude-sonnet-5-5") once call_llm_stub() is replaced. Keeping this as its own field
/// from day one means a future query can separate "how did the stub do" from "how did the real
/// model do" once both kinds of rows exist side by side during the transition.
Property GeneratedBy As %String(MAXLEN = 100) [ InitialExpression = "rule_based_stub_v1" ];

/// Always true today, and must stay true regardless of how confident a future real model
/// claims to be. See this class's top-level comment - this is the property every other piece
/// of this platform's safety story is built around.
Property RequiresHumanApproval As %Boolean [ InitialExpression = 1 ];

/// PENDING (nothing decided yet) / APPROVED / REJECTED. Only the not-yet-built human-approval
/// step is permitted to move a row off PENDING.
Property ApprovalStatus As %String(MAXLEN = 20) [ InitialExpression = "PENDING" ];

/// Who approved or rejected this - a person's identifier, not a system account, once the
/// approval step exists.
Property ApprovedBy As %String(MAXLEN = 100);

/// Free-text note from whoever decided this - why they approved, rejected, or what they did
/// differently instead.
Property ApprovalNotes As %String(MAXLEN = 2000);

/// ISO 8601 timestamp recorded when this recommendation was generated.
Property GeneratedAt As %String(MAXLEN = 32);

/// ISO 8601 timestamp recorded when ApprovalStatus moves away from PENDING.
Property DecidedAt As %String(MAXLEN = 32);

/// Lets a future approval CLI/dashboard efficiently list "everything still waiting on a human".
Index ByApprovalStatus On ApprovalStatus;

/// Lets a dashboard jump from one IntegrationException straight to every recommendation ever
/// generated for it (normally one, but nothing stops this from being regenerated/retried).
Index ByExceptionID On ExceptionID;

/// Persists one recommendation row. Called from RecommendationAPI.cls's POST handler, which is
/// itself called by ai-service/recommendation_agent.py - this class never talks to Python
/// directly, exactly like IntegrationException.RaiseException() before it.
ClassMethod RecordRecommendation(pExceptionID As %Integer, pSourceConfigName As %String, pProposedAction As %String, pConfidence As %Numeric, pEvidenceCited As %String, pReasoning As %String, pGeneratedBy As %String = "rule_based_stub_v1") As %Status
{
    Set tRec = ..%New()
    Set tRec.ExceptionID = pExceptionID
    Set tRec.SourceConfigName = pSourceConfigName
    Set tRec.ProposedAction = $EXTRACT(pProposedAction,1,2000)
    Set tRec.Confidence = pConfidence
    Set tRec.EvidenceCited = $EXTRACT(pEvidenceCited,1,1000)
    Set tRec.Reasoning = $EXTRACT(pReasoning,1,4000)
    Set tRec.GeneratedBy = $SELECT(pGeneratedBy'="":pGeneratedBy, 1:"rule_based_stub_v1")
    Set tRec.GeneratedAt = $REPLACE($ZDATETIME($HOROLOG,3,1)," ","T")
    Quit tRec.%Save()
}

/// Records a human's decision on an existing recommendation. Called from ExceptionAPI.cls's
/// PUT /recommendations/:id handler, which is itself called by ai-service/approval_cli.py - the
/// first (and, until the React dashboard exists, only) place a human actually decides anything
/// about a recommendation.
///
/// Two deliberate guards, both load-bearing:
/// 1. pApprovalStatus must be exactly "APPROVED" or "REJECTED" - anything else is rejected
///    outright, so a typo in the CLI or a future caller can never silently leave a row in some
///    third, unrecognized state.
/// 2. A recommendation that isn't currently PENDING refuses the update instead of silently
///    overwriting an earlier decision. Two people (or one person running the CLI twice) must
///    never be able to clobber each other's review - the first decision made on a row is the
///    one that stands, and anyone trying to change it needs to notice and go fix that directly
///    (not yet built - today this just fails loudly, which is the safe default).
ClassMethod RecordDecision(pID As %Integer, pApprovalStatus As %String, pApprovedBy As %String, pApprovalNotes As %String) As %Status
{
    Set tRec = ..%OpenId(pID,,.tSC)
    If $$$ISERR(tSC) Quit tSC

    If (pApprovalStatus '= "APPROVED") && (pApprovalStatus '= "REJECTED") {
        Quit $$$ERROR($$$GeneralError, "approvalStatus must be APPROVED or REJECTED, got: '"_pApprovalStatus_"'")
    }

    If tRec.ApprovalStatus '= "PENDING" {
        Quit $$$ERROR($$$GeneralError, "Recommendation #"_pID_" was already decided (current status: "_tRec.ApprovalStatus_") - refusing to overwrite an existing decision.")
    }

    Set tRec.ApprovalStatus = pApprovalStatus
    Set tRec.ApprovedBy = pApprovedBy
    Set tRec.ApprovalNotes = pApprovalNotes
    Set tRec.DecidedAt = $REPLACE($ZDATETIME($HOROLOG,3,1)," ","T")
    Quit tRec.%Save()
}

}
