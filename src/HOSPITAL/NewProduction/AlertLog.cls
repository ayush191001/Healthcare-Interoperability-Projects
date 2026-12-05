/// Persistent record of every integration alert raised by the production (AD01/AD03/AD08
/// processing failures). This is the durable audit trail that a future AI exception-investigation
/// agent (see docs/IHIP-ARCHITECTURE.md, Phase 4) will read from instead of parsing the event log.
Class HOSPITAL.NewProduction.AlertLog Extends %Persistent
{

/// The business host that raised the alert, e.g. HOSPITAL.NewProduction.AD03.
Property SourceConfigName As %String(MAXLEN = 128);

/// The alert text. By convention AD01/AD03/AD08 include the MessageRegistry ID and the
/// underlying %Status error text, so an alert is traceable back to one inbound HL7 message.
Property AlertText As %String(MAXLEN = 4000);

/// ISO 8601 timestamp recorded when the alert was logged.
Property LoggedAt As %String(MAXLEN = 32);

/// Operator review status: NEW, ACKNOWLEDGED, RESOLVED.
Property ReviewStatus As %String(MAXLEN = 20) [ InitialExpression = "NEW" ];

Storage Default
{
<Type>%Storage.Persistent</Type>
}

}
