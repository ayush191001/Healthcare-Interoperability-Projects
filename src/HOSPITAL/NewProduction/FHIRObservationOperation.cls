/// Creates one FHIR Observation (one lab result value) via conditional-create.
/// Uses FHIRRetryUtils.SendWithRetry so a transient failure is retried automatically.
Class HOSPITAL.NewProduction.FHIRObservationOperation Extends Ens.BusinessOperation
{

Parameter ADAPTER = "EnsLib.HTTP.OutboundAdapter";

Method SendObservation(pRequest As HOSPITAL.NewProduction.FHIRObservationRequest, Output pResponse As HOSPITAL.NewProduction.FHIRObservationResponse) As %Status
{
    Set pResponse = ##class(HOSPITAL.NewProduction.FHIRObservationResponse).%New()

    // NOTE: "Quit <value>" is not allowed directly inside a Catch block (same
    // restriction as "Quit <value>" inside a FOR loop) - it only exits the Try/Catch,
    // discarding the value. Set a flag inside Catch, then Quit with it afterward.
    Set tParseError = ""
    Try {
        Set tResource = ##class(%DynamicObject).%FromJSON(pRequest.ObservationJSON)
    } Catch ex {
        Set tParseError = "Invalid FHIR Observation JSON"
    }
    If tParseError '= "" {
        Quit $$$ERROR($$$GeneralError, tParseError)
    }

    If '$IsObject(tResource) {
        Quit $$$ERROR($$$GeneralError, "FHIR Observation JSON did not produce an object")
    }
    If tResource.resourceType '= "Observation" {
        Quit $$$ERROR($$$GeneralError, "Resource type must be Observation")
    }
    If '$IsObject(tResource.identifier) {
        Quit $$$ERROR($$$GeneralError, "FHIR Observation has no identifier array")
    }

    Set tIdentifier = tResource.identifier.%Get(0)
    If '$IsObject(tIdentifier) {
        Quit $$$ERROR($$$GeneralError, "FHIR Observation identifier is missing")
    }
    Set tSystem = tIdentifier.system
    Set tValue = tIdentifier.value
    If (tSystem = "") || (tValue = "") {
        Quit $$$ERROR($$$GeneralError, "Observation identifier system/value is missing")
    }

    Set tHttpRequest = ##class(%Net.HttpRequest).%New()
    Set tBody = ##class(%GlobalBinaryStream).%New()
    Do tBody.Write(pRequest.ObservationJSON)
    Do tBody.Rewind()
    Set tHttpRequest.EntityBody = tBody
    Set tHttpRequest.ContentType = "application/fhir+json"
    Set tSC = tHttpRequest.SetHeader("Accept", "application/fhir+json")
    Quit:$$$ISERR(tSC) tSC
    Set tSC = tHttpRequest.SetHeader("If-None-Exist", "identifier="_tSystem_"|"_tValue)
    Quit:$$$ISERR(tSC) tSC

    Set tSC = ##class(HOSPITAL.NewProduction.FHIRRetryUtils).SendWithRetry(
        ..Adapter, "POST", tHttpRequest, ..Adapter.URL, .tHttpResponse, "Observation create"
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
        Quit $$$ERROR($$$GeneralError, "FHIR Observation POST failed: HTTP "_pResponse.FHIRStatusCode_" "_pResponse.FHIRStatusLine_" "_$EXTRACT(pResponse.FHIRResponseBody,1,1000))
    }

    Quit $$$OK
}

XData MessageMap
{
<MapItems>
    <MapItem MessageType="HOSPITAL.NewProduction.FHIRObservationRequest">
        <Method>SendObservation</Method>
    </MapItem>
</MapItems>
}

}
