/// Persists every Ens.Alert routed to it (see AlertRule), so integration failures are durably
/// recorded instead of only appearing transiently in the Event Log. Pure ObjectScript handling
/// of Ens.AlertRequest; no outbound adapter is needed.
Class HOSPITAL.NewProduction.AlertLogOperation Extends Ens.BusinessOperation
{

Parameter ADAPTER = "";

Method ProcessAlert(pRequest As Ens.AlertRequest, Output pResponse As Ens.Response) As %Status
{
    Set tLog = ##class(HOSPITAL.NewProduction.AlertLog).%New()
    Set tLog.SourceConfigName = pRequest.SourceConfigName
    Set tLog.AlertText = pRequest.AlertText
    Set tLog.LoggedAt = $REPLACE($ZDATETIME($HOROLOG,3,1)," ","T")

    Quit tLog.%Save()
}

XData MessageMap
{
<MapItems>
    <MapItem MessageType="Ens.AlertRequest">
        <Method>ProcessAlert</Method>
    </MapItem>
</MapItems>
}

}
