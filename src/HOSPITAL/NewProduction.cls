Class HOSPITAL.NewProduction Extends Ens.Production
{

XData ProductionDefinition
{
<Production Name="HOSPITAL.NewProduction" LogGeneralTraceEvents="false">
  <Description></Description>
  <ActorPoolSize>2</ActorPoolSize>
  <Item Name="MsgRouter" Category="" ClassName="EnsLib.HL7.MsgRouter.RoutingEngine" PoolSize="1" Enabled="true" Foreground="false" Comment="This handles message routing logic." LogTraceEvents="false" Schedule="">
    <Setting Target="Host" Name="Validation"></Setting>
    <Setting Target="Host" Name="BusinessRuleName">HOSPITAL.NewProduction.RoutingRule</Setting>
    <Setting Target="Host" Name="BadMessageHandler">BadMessageHandler</Setting>
  </Item>
  <Item Name="BadMessageHandler" Category="" ClassName="EnsLib.HL7.Operation.FileOperation" PoolSize="1" Enabled="false" Foreground="false" Comment="Bad messages are sent to this operation." LogTraceEvents="false" Schedule="">
  </Item>
  <Item Name="Ens.Alert" Category="" ClassName="EnsLib.MsgRouter.RoutingEngine" PoolSize="0" Enabled="true" Foreground="false" Comment="This handles Alert routing logic." LogTraceEvents="false" Schedule="">
    <Setting Target="Host" Name="BusinessRuleName">HOSPITAL.NewProduction.AlertRule</Setting>
  </Item>
  <Item Name="AlertLogOperation" Category="" ClassName="HOSPITAL.NewProduction.AlertLogOperation" PoolSize="1" Enabled="true" Foreground="false" Comment="Persists every integration alert (A01/A03/A08 processing failures) for operator review and future AI-assisted investigation." LogTraceEvents="false" Schedule="">
  </Item>
  <Item Name="EMailAlert" Category="" ClassName="EnsLib.EMail.AlertOperation" PoolSize="1" Enabled="false" Foreground="false" Comment="This sends alerts via e-mail." LogTraceEvents="false" Schedule="">
  </Item>
  <Item Name="PagerAlert" Category="" ClassName="EnsLib.EMail.AlertOperation" PoolSize="1" Enabled="false" Foreground="false" Comment="This sends alerts to a pager via e-mail." LogTraceEvents="false" Schedule="">
  </Item>
  <Item Name="HL7FileService" Category="" ClassName="EnsLib.HL7.Service.FileService" PoolSize="1" Enabled="false" Foreground="false" Comment="This is a default HL7 File Service." LogTraceEvents="false" Schedule="">
    <Setting Target="Host" Name="TargetConfigNames">MsgRouter</Setting>
  </Item>
  <Item Name="HL7FileOperation" Category="" ClassName="EnsLib.HL7.Operation.FileOperation" PoolSize="1" Enabled="true" Foreground="false" Comment="This is a default HL7 File Operation." LogTraceEvents="false" Schedule="">
    <Setting Target="Adapter" Name="FilePath">C:\IRISLab\HL7Output\</Setting>
  </Item>
  <Item Name="ADT_TCP_Service" Category="Healthcare" ClassName="EnsLib.HL7.Service.TCPService" PoolSize="1" Enabled="true" Foreground="false" Comment="Receives synthetic hospital ADT A01 messages over TCP" LogTraceEvents="false" Schedule="">
    <Setting Target="Host" Name="MessageSchemaCategory">2.5</Setting>
    <Setting Target="Host" Name="TargetConfigNames">MsgRouter</Setting>
    <Setting Target="Adapter" Name="Port">2575</Setting>
    <Setting Target="Host" Name="Framing">MLLP</Setting>
    <Setting Target="Adapter" Name="StayConnected">0</Setting>
  </Item>
  <Item Name="HOSPITAL.NewProduction.AD01" Category="ADT_FHIR_Process" ClassName="HOSPITAL.NewProduction.AD01" PoolSize="1" Enabled="true" Foreground="false" Comment="" LogTraceEvents="true" Schedule="">
  </Item>
  <Item Name="HOSPITAL.NewProduction.AD03" Category="ADT_FHIR_Process" ClassName="HOSPITAL.NewProduction.AD03" PoolSize="1" Enabled="true" Foreground="false" Comment="ADT A03 discharge processing: search/verify/update the matching FHIR Encounter." LogTraceEvents="true" Schedule="">
  </Item>
  <Item Name="HOSPITAL.NewProduction.AD08" Category="ADT_FHIR_Process" ClassName="HOSPITAL.NewProduction.AD08" PoolSize="1" Enabled="true" Foreground="false" Comment="ADT A08 patient demographic update: search/verify/merge/update the matching FHIR Patient." LogTraceEvents="true" Schedule="">
  </Item>
  <Item Name="HOSPITAL.NewProduction.OR01" Category="Lab_FHIR_Process" ClassName="HOSPITAL.NewProduction.OR01" PoolSize="1" Enabled="true" Foreground="false" Comment="ORU R01 lab result processing: builds and posts FHIR ServiceRequest, Observation(s) and DiagnosticReport." LogTraceEvents="true" Schedule="">
  </Item>
  <Item Name="FHIRPatientOperation" Category="" ClassName="HOSPITAL.NewProduction.FHIRPatientOperation" PoolSize="1" Enabled="true" Foreground="false" Comment="" LogTraceEvents="false" Schedule="">
    <Setting Target="Adapter" Name="ExtraHeaders">Content-Type:application/fhir+json,Accept:application/fhir+json</Setting>
    <Setting Target="Adapter" Name="HTTPPort">443</Setting>
    <Setting Target="Adapter" Name="HTTPServer">hapi.fhir.org</Setting>
    <Setting Target="Adapter" Name="SSLConfig">FHIRClientTLS</Setting>
    <Setting Target="Adapter" Name="URL">/baseR4/Patient</Setting>
  </Item>
  <Item Name="FHIREncounterOperation" Category="" ClassName="HOSPITAL.NewProduction.FHIREncounterOperation" PoolSize="1" Enabled="true" Foreground="false" Comment="" LogTraceEvents="false" Schedule="">
    <Setting Target="Adapter" Name="HTTPPort">443</Setting>
    <Setting Target="Adapter" Name="HTTPServer">hapi.fhir.org</Setting>
    <Setting Target="Adapter" Name="SSLConfig">FHIRClientTLS</Setting>
    <Setting Target="Adapter" Name="URL">/baseR4/Encounter</Setting>
  </Item>
  <Item Name="FHIRServiceRequestOperation" Category="" ClassName="HOSPITAL.NewProduction.FHIRServiceRequestOperation" PoolSize="1" Enabled="true" Foreground="false" Comment="" LogTraceEvents="false" Schedule="">
    <Setting Target="Adapter" Name="ExtraHeaders">Content-Type:application/fhir+json,Accept:application/fhir+json</Setting>
    <Setting Target="Adapter" Name="HTTPPort">443</Setting>
    <Setting Target="Adapter" Name="HTTPServer">hapi.fhir.org</Setting>
    <Setting Target="Adapter" Name="SSLConfig">FHIRClientTLS</Setting>
    <Setting Target="Adapter" Name="URL">/baseR4/ServiceRequest</Setting>
  </Item>
  <Item Name="FHIRObservationOperation" Category="" ClassName="HOSPITAL.NewProduction.FHIRObservationOperation" PoolSize="1" Enabled="true" Foreground="false" Comment="" LogTraceEvents="false" Schedule="">
    <Setting Target="Adapter" Name="ExtraHeaders">Content-Type:application/fhir+json,Accept:application/fhir+json</Setting>
    <Setting Target="Adapter" Name="HTTPPort">443</Setting>
    <Setting Target="Adapter" Name="HTTPServer">hapi.fhir.org</Setting>
    <Setting Target="Adapter" Name="SSLConfig">FHIRClientTLS</Setting>
    <Setting Target="Adapter" Name="URL">/baseR4/Observation</Setting>
  </Item>
  <Item Name="FHIRDiagnosticReportOperation" Category="" ClassName="HOSPITAL.NewProduction.FHIRDiagnosticReportOperation" PoolSize="1" Enabled="true" Foreground="false" Comment="" LogTraceEvents="false" Schedule="">
    <Setting Target="Adapter" Name="ExtraHeaders">Content-Type:application/fhir+json,Accept:application/fhir+json</Setting>
    <Setting Target="Adapter" Name="HTTPPort">443</Setting>
    <Setting Target="Adapter" Name="HTTPServer">hapi.fhir.org</Setting>
    <Setting Target="Adapter" Name="SSLConfig">FHIRClientTLS</Setting>
    <Setting Target="Adapter" Name="URL">/baseR4/DiagnosticReport</Setting>
  </Item>
</Production>
}

}
