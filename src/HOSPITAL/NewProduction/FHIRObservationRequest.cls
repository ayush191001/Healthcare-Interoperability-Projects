Class HOSPITAL.NewProduction.FHIRObservationRequest Extends Ens.Request
{

Property ObservationJSON As %String(MAXLEN = 32000);

Storage Default
{
<Data name="FHIRObservationRequestDefaultData">
<Subscript>"FHIRObservationRequest"</Subscript>
<Value name="1">
<Value>ObservationJSON</Value>
</Value>
</Data>
<DefaultData>FHIRObservationRequestDefaultData</DefaultData>
<Type>%Storage.Persistent</Type>
}

}
