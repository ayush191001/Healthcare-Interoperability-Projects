/// Phase 4: a small, read-only REST endpoint so the ai-service/ Python process can read
/// IntegrationException rows without needing a compiled database driver at all.
///
/// Why this exists instead of exception_agent.py talking to IRIS directly via the Native API
/// for Python (the original plan): that driver ships compiled/binary code, and a brand-new
/// Python release (3.15) doesn't have a compatible build yet - this is a timing problem with
/// any compiled driver, not specific to that one package. A plain HTTP+JSON endpoint sidesteps
/// it entirely, since the Python side only needs `httpx`, which has no compiled parts at all.
/// It's also a more realistic pattern in general: an external service talking to a database
/// through an API boundary, rather than being handed a raw DB connection.
///
/// Originally read-only by construction - this class now also has one narrow, deliberate
/// exception to that (Phase 4, recommendations): a POST route that lets
/// ai-service/recommendation_agent.py persist the recommendations it generates, instead of them
/// only ever existing as stdout. This does NOT weaken the "AI never writes to IRIS/FHIR clinical
/// data" principle from docs/IHIP-ARCHITECTURE.md - CreateRecommendation() below only ever
/// inserts a row into the new, purely-additive IntegrationRecommendation table (a proposal
/// record), never a FHIR resource and never anything MessageRegistry/IntegrationException/the
/// BPL productions depend on. There is still no route anywhere in this file, or in
/// fhir_mcp_server.py, that can write to a clinical resource - that capability still doesn't
/// exist, which remains the point: it's not merely withheld by instruction, there is no code
/// path for it.
///
/// Kept in this same class (rather than a new ExceptionAPI-sibling file) so it reuses the Web
/// Application you already set up in the Management Portal - no new manual setup step needed.
Class HOSPITAL.NewProduction.ExceptionAPI Extends %CSP.REST
{

Parameter CHARSET = "UTF-8";

Parameter CONTENTTYPE = "application/json";

/// No session/cookie machinery needed for a small API called by a local script.
Parameter UseSession = 0;

XData UrlMap [ XMLNamespace = "http://www.intersystems.com/urlmap" ]
{
<Routes>
<Route Url="/exceptions" Method="GET" Call="GetOpenExceptions"/>
<Route Url="/recommendations" Method="GET" Call="GetRecommendations"/>
<Route Url="/recommendations" Method="POST" Call="CreateRecommendation"/>
<Route Url="/recommendations/:id" Method="PUT" Call="DecideRecommendation"/>
</Routes>
}

/// Returns every open (ReviewStatus='NEW') IntegrationException row as a JSON array, most
/// recent first - the exact same SQL exception_agent.py was going to run itself before this
/// REST layer replaced the direct-DB-driver approach.
ClassMethod GetOpenExceptions() As %Status
{
    Set tResult = ##class(%DynamicArray).%New()

    Set tStatement = ##class(%SQL.Statement).%New()
    Set tSC = tStatement.%Prepare(
        "SELECT ID, SourceConfigName, RegistryID, MessageControlID, MessageType, "_
        "ReasonCode, Category, ErrorText, CorrelationContext, RaisedAt, ReviewStatus "_
        "FROM HOSPITAL_NewProduction.IntegrationException "_
        "WHERE ReviewStatus = 'NEW' "_
        "ORDER BY ID DESC"
    )
    If $$$ISERR(tSC) {
        Write tResult.%ToJSON()
        Quit $$$OK
    }

    Set tRS = tStatement.%Execute()
    While tRS.%Next() {
        Set tRow = ##class(%DynamicObject).%New()
        Set tRow.id = tRS.%Get("ID")
        Set tRow.sourceConfigName = tRS.%Get("SourceConfigName")
        Set tRow.registryID = tRS.%Get("RegistryID")
        Set tRow.messageControlID = tRS.%Get("MessageControlID")
        Set tRow.messageType = tRS.%Get("MessageType")
        Set tRow.reasonCode = tRS.%Get("ReasonCode")
        Set tRow.category = tRS.%Get("Category")
        Set tRow.errorText = tRS.%Get("ErrorText")
        Set tRow.correlationContext = tRS.%Get("CorrelationContext")
        Set tRow.raisedAt = tRS.%Get("RaisedAt")
        Set tRow.reviewStatus = tRS.%Get("ReviewStatus")
        Do tResult.%Push(tRow)
    }

    Write tResult.%ToJSON()
    Quit $$$OK
}

/// Returns IntegrationRecommendation rows as a JSON array, most recent first. Optional
/// ?status=PENDING|APPROVED|REJECTED query parameter filters by ApprovalStatus - omit it to get
/// every recommendation regardless of status (useful for an audit view; the not-yet-built
/// approval CLI will always pass status=PENDING, since that's the only thing it should act on).
ClassMethod GetRecommendations() As %Status
{
    Set tResult = ##class(%DynamicArray).%New()
    Set tStatusFilter = %request.Get("status","")

    Set tSQL = "SELECT ID, ExceptionID, SourceConfigName, ProposedAction, Confidence, "_
        "EvidenceCited, Reasoning, GeneratedBy, RequiresHumanApproval, ApprovalStatus, "_
        "ApprovedBy, ApprovalNotes, GeneratedAt, DecidedAt "_
        "FROM HOSPITAL_NewProduction.IntegrationRecommendation"
    If tStatusFilter '= "" {
        Set tSQL = tSQL _ " WHERE ApprovalStatus = ?"
    }
    Set tSQL = tSQL _ " ORDER BY ID DESC"

    Set tStatement = ##class(%SQL.Statement).%New()
    Set tSC = tStatement.%Prepare(tSQL)
    If $$$ISERR(tSC) {
        Write tResult.%ToJSON()
        Quit $$$OK
    }

    Set tRS = $SELECT(tStatusFilter'="":tStatement.%Execute(tStatusFilter), 1:tStatement.%Execute())
    While tRS.%Next() {
        Set tRow = ##class(%DynamicObject).%New()
        Set tRow.id = tRS.%Get("ID")
        Set tRow.exceptionId = tRS.%Get("ExceptionID")
        Set tRow.sourceConfigName = tRS.%Get("SourceConfigName")
        Set tRow.proposedAction = tRS.%Get("ProposedAction")
        Set tRow.confidence = tRS.%Get("Confidence")
        Set tRow.evidenceCited = tRS.%Get("EvidenceCited")
        Set tRow.reasoning = tRS.%Get("Reasoning")
        Set tRow.generatedBy = tRS.%Get("GeneratedBy")
        Set tRow.requiresHumanApproval = tRS.%Get("RequiresHumanApproval")
        Set tRow.approvalStatus = tRS.%Get("ApprovalStatus")
        Set tRow.approvedBy = tRS.%Get("ApprovedBy")
        Set tRow.approvalNotes = tRS.%Get("ApprovalNotes")
        Set tRow.generatedAt = tRS.%Get("GeneratedAt")
        Set tRow.decidedAt = tRS.%Get("DecidedAt")
        Do tResult.%Push(tRow)
    }

    Write tResult.%ToJSON()
    Quit $$$OK
}

/// Persists one recommendation from a JSON POST body. This is the one write route in this
/// class - see this class's top-level comment for why that's still safe: it only ever inserts
/// into IntegrationRecommendation (a proposal record), never into FHIR or anything the BPL
/// productions depend on.
///
/// Expected JSON body (all fields from recommendation_agent.py's output, plus the exception
/// row's own id and sourceConfigName):
/// {"exceptionId":1,"sourceConfigName":"HOSPITAL.NewProduction.OR01",
///  "proposedAction":"...","confidence":0.6,"evidenceCited":"[\"patient\",\"encounter\"]",
///  "reasoning":"...","generatedBy":"rule_based_stub_v1"}
ClassMethod CreateRecommendation() As %Status
{
    Set tResult = ##class(%DynamicObject).%New()
    Try {
        Set tBody = ##class(%DynamicObject).%FromJSON(%request.Content)

        Set tSC = ##class(HOSPITAL.NewProduction.IntegrationRecommendation).RecordRecommendation(
            tBody.exceptionId,
            tBody.sourceConfigName,
            tBody.proposedAction,
            tBody.confidence,
            tBody.evidenceCited,
            tBody.reasoning,
            tBody.generatedBy
        )

        Set tResult.success = $$$ISOK(tSC)
        If $$$ISERR(tSC) {
            Set tResult.error = $System.Status.GetOneStatusText(tSC)
        }
    } Catch ex {
        Set tResult.success = 0
        Set tResult.error = ex.DisplayString()
    }

    Write tResult.%ToJSON()
    Quit $$$OK
}

/// Records a human's decision (APPROVED/REJECTED) on one recommendation - called by
/// ai-service/approval_cli.py, the first place in this project a human actually decides
/// anything. This is the second write route in this class; see this class's top-level comment
/// and IntegrationRecommendation.RecordDecision()'s comment for the safety reasoning (it refuses
/// to overwrite a decision that already exists, and refuses any status other than
/// APPROVED/REJECTED). Deciding is NOT acting: nothing here, or anywhere yet in this project,
/// does anything to FHIR or a clinical resource as a result of an APPROVED row - that's the
/// separate, not-yet-built, controlled execution step.
///
/// Expected JSON body: {"approvalStatus":"APPROVED","approvedBy":"...","approvalNotes":"..."}
ClassMethod DecideRecommendation(pID As %Integer) As %Status
{
    Set tResult = ##class(%DynamicObject).%New()
    Try {
        Set tBody = ##class(%DynamicObject).%FromJSON(%request.Content)

        Set tSC = ##class(HOSPITAL.NewProduction.IntegrationRecommendation).RecordDecision(
            pID,
            tBody.approvalStatus,
            tBody.approvedBy,
            tBody.approvalNotes
        )

        Set tResult.success = $$$ISOK(tSC)
        If $$$ISERR(tSC) {
            Set tResult.error = $System.Status.GetOneStatusText(tSC)
        }
    } Catch ex {
        Set tResult.success = 0
        Set tResult.error = ex.DisplayString()
    }

    Write tResult.%ToJSON()
    Quit $$$OK
}

}
