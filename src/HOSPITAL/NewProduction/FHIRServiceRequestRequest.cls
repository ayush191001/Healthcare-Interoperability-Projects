Class HOSPITAL.NewProduction.FHIRServiceRequestRequest Extends Ens.Request
{

Property ServiceRequestJSON As %String(MAXLEN = 32000);

Storage Default
{
<Data name="FHIRServiceRequestRequestDefaultData">
<Subscript>"FHIRServiceRequestRequest"</Subscript>
<Value name="1">
<Value>ServiceRequestJSON</Value>
</Value>
</Data>
<DefaultData>FHIRServiceRequestRequestDefaultData</DefaultData>
<Type>%Storage.Persistent</Type>
}

}
