/// Creates a FHIR ServiceRequest (the lab order) via conditional-create, identically to
/// how FHIRPatientOperation/FHIREncounterOperation create their resources — the only
/// difference is this uses FHIRRetryUtils.SendWithRetry instead of a single direct
/// Adapter call, so a transient network/server failure is retried automatically.
Class HOSPITAL.NewProduction.FHIRServiceRequestOperation Extends Ens.BusinessOperation
{

Parameter ADAPTER = "EnsLib.HTTP.OutboundAdapter";

Method SendServiceRequest(pRequest As HOSPITAL.NewProduction.FHIRServiceRequestRequest, Output pResponse As HOSPITAL.NewProduction.FHIRServiceRequestResponse) As %Status
{
    Set pResponse = ##class(HOSPITAL.NewProduction.FHIRServiceRequestResponse).%New()

    // NOTE: "Quit <value>" is not allowed directly inside a Catch block (same
    // restriction as "Quit <value>" inside a FOR loop) - it only exits the Try/Catch,
    // discarding the value. Set a flag inside Catch, then Quit with it afterward.
    Set tParseError = ""
    Try {
        Set tResource = ##class(%DynamicObject).%FromJSON(pRequest.ServiceRequestJSON)
    } Catch ex {
        Set tParseError = "Invalid FHIR ServiceRequest JSON"
    }
    If tParseError '= "" {
        Quit $$$ERROR($$$GeneralError, tParseError)
    }

    If '$IsObject(tResource) {
        Quit $$$ERROR($$$GeneralError, "FHIR ServiceRequest JSON did not produce an object")
    }
    If tResource.resourceType '= "ServiceRequest" {
        Quit $$$ERROR($$$GeneralError, "Resource type must be ServiceRequest")
    }
    If '$IsObject(tResource.identifier) {
        Quit $$$ERROR($$$GeneralError, "FHIR ServiceRequest has no identifier array")
    }

    Set tIdentifier = tResource.identifier.%Get(0)
    If '$IsObject(tIdentifier) {
        Quit $$$ERROR($$$GeneralError, "FHIR ServiceRequest identifier is missing")
    }
    Set tSystem = tIdentifier.system
    Set tValue = tIdentifier.value
    If (tSystem = "") || (tValue = "") {
        Quit $$$ERROR($$$GeneralError, "ServiceRequest identifier system/value is missing")
    }

    Set tHttpRequest = ##class(%Net.HttpRequest).%New()
    Set tBody = ##class(%GlobalBinaryStream).%New()
    Do tBody.Write(pRequest.ServiceRequestJSON)
    Do tBody.Rewind()
    Set tHttpRequest.EntityBody = tBody
    Set tHttpRequest.ContentType = "application/fhir+json"
    Set tSC = tHttpRequest.SetHeader("Accept", "application/fhir+json")
    Quit:$$$ISERR(tSC) tSC
    Set tSC = tHttpRequest.SetHeader("If-None-Exist", "identifier="_tSystem_"|"_tValue)
    Quit:$$$ISERR(tSC) tSC

    Set tSC = ##class(HOSPITAL.NewProduction.FHIRRetryUtils).SendWithRetry(
        ..Adapter, "POST", tHttpRequest, ..Adapter.URL, .tHttpResponse, "ServiceRequest create"
    )
    Quit:$$$ISERR(tSC) tSC

    If '$IsObject(tHttpResponse) {
        Quit $$$ERROR($$$GeneralError, "HTTP request returned no response object")
    }

    Set pResponse.FHIRStatusCode = tHttpResponse.StatusCode
    Set pResponse.FHIRStatusLine = tHttpResponse.StatusLine
    Set pResponse.ResourceLocation = tHttpResponse.GetHeader("Location")
    Set pResponse.FHIRResponseBody = ""
    If $IsObject(tHttpResponse.Data) {
        Do tHttpResponse.Data.Rewind()
        Set pResponse.FHIRResponseBody = tHttpResponse.Data.Read(32000)
    }

    If (pResponse.FHIRStatusCode < 200) || (pResponse.FHIRStatusCode > 299) {
        Quit $$$ERROR($$$GeneralError, "FHIR ServiceRequest POST failed: HTTP "_pResponse.FHIRStatusCode_" "_pResponse.FHIRStatusLine_" "_$EXTRACT(pResponse.FHIRResponseBody,1,1000))
    }

    Quit $$$OK
}

XData MessageMap
{
<MapItems>
    <MapItem MessageType="HOSPITAL.NewProduction.FHIRServiceRequestRequest">
        <Method>SendServiceRequest</Method>
    </MapItem>
</MapItems>
}

}
