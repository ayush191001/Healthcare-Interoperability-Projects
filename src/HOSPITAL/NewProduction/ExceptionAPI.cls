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
/// This class is read-only by construction - it only ever SELECTs. There is no POST/PUT/DELETE
/// route defined, the same "the capability to write doesn't exist here" principle already used
/// in ai-service/fhir_mcp_server.py.
Class HOSPITAL.NewProduction.ExceptionAPI Extends %CSP.REST
{

Parameter CHARSET = "UTF-8";

Parameter CONTENTTYPE = "application/json";

/// No session/cookie machinery needed for a small read-only API called by a local script.
Parameter UseSession = 0;

XData UrlMap [ XMLNamespace = "http://www.intersystems.com/urlmap" ]
{
<Routes>
<Route Url="/exceptions" Method="GET" Call="GetOpenExceptions"/>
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

}
