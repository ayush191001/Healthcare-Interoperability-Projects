Class HOSPITAL.NewProduction.FHIRDiagnosticReportRequest Extends Ens.Request
{

Property DiagnosticReportJSON As %String(MAXLEN = 32000);

Storage Default
{
<Data name="FHIRDiagnosticReportRequestDefaultData">
<Subscript>"FHIRDiagnosticReportRequest"</Subscript>
<Value name="1">
<Value>DiagnosticReportJSON</Value>
</Value>
</Data>
<DefaultData>FHIRDiagnosticReportRequestDefaultData</DefaultData>
<Type>%Storage.Persistent</Type>
}

}
