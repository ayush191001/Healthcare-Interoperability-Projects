/// Routes every Ens.Alert raised by AD01/AD03/AD08 to a durable alert log instead of letting
/// it only surface transiently in the Event Log.
Class HOSPITAL.NewProduction.AlertRule Extends Ens.Rule.Definition
{

Parameter RuleAssistClass = "EnsLib.MsgRouter.RuleAssist";

XData RuleDefinition [ XMLNamespace = "http://www.intersystems.com/rule" ]
{
<ruleDefinition alias="" context="EnsLib.MsgRouter.RoutingEngine" production="HOSPITAL.NewProduction">
<ruleSet name="" effectiveBegin="" effectiveEnd="">
<rule name="RouteAllAlertsToLog">
<when condition="1" comment="Persist every integration alert for operator review and future AI-assisted investigation">
<send transform="" target="AlertLogOperation"></send>
</when>
</rule>
</ruleSet>
</ruleDefinition>
}

}
