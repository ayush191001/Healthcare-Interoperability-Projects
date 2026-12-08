Class HOSPITAL.NewProduction.AD03 Extends Ens.BusinessProcessBPL
{

ClassMethod ParseA03Message(
    message As EnsLib.HL7.Message,
    Output dischargeRequest As HOSPITAL.NewProduction.FHIRDischargeRequest,
    Output sendingApplication As %String,
    Output sendingFacility As %String,
    Output messageType As %String
) As %Status
{
    Set tSC = $$$OK

    // Convert HL7 message object to raw HL7 text
    Set hl7Text = message.OutputToString("", "", .tSC, "")
    Quit:$$$ISERR(tSC) tSC

    // Normalize line endings
    Set hl7Text = $REPLACE(hl7Text, $CHAR(13,10), $CHAR(13))

    // Find the required segments
    Set msh = ""
    Set pid = ""
    Set pv1 = ""

    For i = 1:1:$LENGTH(hl7Text, $CHAR(13)) {
        Set segment = $PIECE(hl7Text, $CHAR(13), i)
        Set segmentName = $PIECE(segment, "|", 1)

        If segmentName = "MSH" {
            Set msh = segment
        }
        ElseIf segmentName = "PID" {
            Set pid = segment
        }
        ElseIf segmentName = "PV1" {
            Set pv1 = segment
        }
    }

    // Validate required segments
    If msh = "" {
        Quit $$$ERROR($$$GeneralError, "MSH segment is missing")
    }

    If pid = "" {
        Quit $$$ERROR($$$GeneralError, "PID segment is missing")
    }

    If pv1 = "" {
        Quit $$$ERROR($$$GeneralError, "PV1 segment is missing")
    }

    // Extract MSH fields
    Set messageType = $PIECE(msh, "|", 9)
    Set messageControlID = $PIECE(msh, "|", 10)
    Set sendingApplication = $PIECE(msh, "|", 3)
    Set sendingFacility = $PIECE(msh, "|", 4)

    If ($PIECE(messageType, "^", 1) '= "ADT") ||
       ($PIECE(messageType, "^", 2) '= "A03") {
        Quit $$$ERROR($$$GeneralError, "Expected ADT A03 message")
    }

    If messageControlID = "" {
        Quit $$$ERROR($$$GeneralError, "MSH-10 Message Control ID is missing")
    }

    If sendingApplication = "" {
        Quit $$$ERROR($$$GeneralError, "MSH-3 Sending Application is missing")
    }

    If sendingFacility = "" {
        Quit $$$ERROR($$$GeneralError, "MSH-4 Sending Facility is missing")
    }

    // Extract PID-3 Patient Identifier
    Set patientIdentifier = $PIECE($PIECE(pid, "|", 4), "^", 1)

    If patientIdentifier = "" {
        Quit $$$ERROR($$$GeneralError, "PID-3 Patient Identifier is missing")
    }

    // Extract PV1-19 Visit Number
    Set visitNumber = $PIECE(pv1, "|", 20)

    If visitNumber = "" {
        Quit $$$ERROR($$$GeneralError, "PV1-19 Visit Number is missing")
    }

    // Extract PV1-45 Discharge Date/Time
    Set dischargeDateTime = $PIECE(pv1, "|", 46)

    If dischargeDateTime = "" {
        Quit $$$ERROR($$$GeneralError, "PV1-45 Discharge Date/Time is missing")
    }

    If $LENGTH(dischargeDateTime) < 8 {
        Quit $$$ERROR($$$GeneralError, "Invalid PV1-45 Discharge Date/Time")
    }

    // Build discharge request
    Set dischargeRequest = ##class(HOSPITAL.NewProduction.FHIRDischargeRequest).%New()

    Set dischargeRequest.PatientIdentifier = patientIdentifier
    Set dischargeRequest.VisitNumber = visitNumber
    Set dischargeRequest.DischargeDateTime = dischargeDateTime
    Set dischargeRequest.MessageControlID = messageControlID

    Quit $$$OK
}


// BPL Definition
XData BPL [ XMLNamespace = "http://www.intersystems.com/bpl" ]
{
<process language='objectscript'
         request='EnsLib.HL7.Message'
         response='Ens.Response'
         height='1000'
         width='1600'>

    <context>

        <property name="PatientIdentifier" type="%String"/>

        <property name="VisitNumber" type="%String"/>

        <property name="DischargeDateTime" type="%String"/>

        <property name="MessageControlID" type="%String"/>

        <property name="FHIRStatusCode" type="%Integer"/>

        <property name="FHIRStatusLine" type="%String"/>

        <property name="FHIRResourceLocation" type="%String"/>

        <property name="RegistryID" type="%String"/>

        <property name="IsDuplicate" type="%Boolean"/>

        <property name="DuplicateStatus" type="%String"/>

    </context>

    <sequence xend='300' yend='300'>
    <scope>
    <sequence>

        <code name="ParseAndValidateA03">
            <![CDATA[
                SET tSC = ##class(HOSPITAL.NewProduction.AD03).ParseA03Message(
                    request,
                    .dischargeRequest,
                    .sendingApplication,
                    .sendingFacility,
                    .messageType
                )

                IF $$$ISERR(tSC) {
                    SET status = tSC
                    QUIT
                }

                SET context.PatientIdentifier = dischargeRequest.PatientIdentifier
                SET context.VisitNumber = dischargeRequest.VisitNumber
                SET context.DischargeDateTime = dischargeRequest.DischargeDateTime
                SET context.MessageControlID = dischargeRequest.MessageControlID

                SET tSC = ##class(HOSPITAL.NewProduction.MessageRegistry).ClaimMessage(
                    sendingApplication,
                    sendingFacility,
                    context.MessageControlID,
                    messageType,
                    .registryID,
                    .isDuplicate,
                    .existingStatus
                )
                IF $$$ISERR(tSC) {
                    SET status = tSC
                    QUIT
                }
                SET context.RegistryID = registryID
                SET context.IsDuplicate = isDuplicate
                SET context.DuplicateStatus = existingStatus
            ]]>
        </code>

        <if condition='context.IsDuplicate=0'>
        <true>
        <sequence>

        <trace value='"ADT A03 validated; ControlID="_context.MessageControlID'/>

        <trace value='"Patient Identifier="_context.PatientIdentifier'/>

        <trace value='"Visit Number="_context.VisitNumber'/>

        <trace value='"Discharge DateTime="_context.DischargeDateTime'/>

        <call name="DischargeFHIREncounter" target="FHIREncounterOperation" async="0">
            <request type="HOSPITAL.NewProduction.FHIRDischargeRequest">
                <assign property="callrequest.PatientIdentifier" value="context.PatientIdentifier"/>
                <assign property="callrequest.VisitNumber" value="context.VisitNumber"/>
                <assign property="callrequest.DischargeDateTime" value="context.DischargeDateTime"/>
                <assign property="callrequest.MessageControlID" value="context.MessageControlID"/>
            </request>
            <response type="HOSPITAL.NewProduction.FHIREncounterResponse">
                <assign property="context.FHIRStatusCode" value="callresponse.FHIRStatusCode"/>
                <assign property="context.FHIRStatusLine" value="callresponse.FHIRStatusLine"/>
                <assign property="context.FHIRResourceLocation" value="callresponse.ResourceLocation"/>
            </response>
        </call>

        <trace value='"A03 FHIR Encounter discharge completed; HTTP "_context.FHIRStatusCode_" "_context.FHIRStatusLine'/>

        <code name="MarkA03Completed">
            <![CDATA[
                SET tSC = ##class(HOSPITAL.NewProduction.MessageRegistry).CompleteMessage(context.RegistryID)
                IF $$$ISERR(tSC) {
                    SET status = tSC
                    QUIT
                }
            ]]>
        </code>

        <trace value='"A03 message registry marked COMPLETED; ID="_context.RegistryID'/>

        </sequence>
        </true>
        <false>
            <trace value='"Duplicate A03 ignored; registry ID="_context.RegistryID_" existing status="_context.DuplicateStatus'/>
        </false>
        </if>

    </sequence>
    <faulthandlers>
    <catchall>
        <code name="MarkA03Failed">
            <![CDATA[
                SET tError = ..%Context.%LastError
                SET tErrorText = $System.Status.GetOneStatusText(tError)
                SET tSC = ##class(HOSPITAL.NewProduction.MessageRegistry).FailMessage(context.RegistryID,tErrorText)

                // Phase 3: additive structured exception record (does not replace the
                // FailMessage/alert above, which still run exactly as before).
                // Bugfix: this fault handler now wraps the ENTIRE process body, including
                // the initial parse/validate step, so these context properties may still
                // be unset if the failure happened before ParseAndValidateA03 finished.
                SET tCorrelation = ##class(%DynamicObject).%New()
                SET tCorrelation.patientIdentifier = context.PatientIdentifier
                SET tCorrelation.visitNumber = context.VisitNumber
                SET tCorrelation.dischargeDateTime = context.DischargeDateTime
                SET tSC2 = ##class(HOSPITAL.NewProduction.IntegrationException).RaiseException(
                    "HOSPITAL.NewProduction.AD03",
                    context.RegistryID,
                    context.MessageControlID,
                    "ADT^A03",
                    ##class(HOSPITAL.NewProduction.IntegrationException).ClassifyReasonFromText(tErrorText),
                    tErrorText,
                    tCorrelation.%ToJSON()
                )

                SET status = tError
            ]]>
        </code>
        <trace value='"A03 processing failed; registry ID="_context.RegistryID_" error="_$System.Status.GetOneStatusText(..%Context.%LastError)'/>
        <alert value='"A03 processing failed; registry ID="_context.RegistryID_" error="_$System.Status.GetOneStatusText(..%Context.%LastError)'/>
    </catchall>
    </faulthandlers>
    </scope>
    </sequence>

</process>
}

Storage Default
{
<Type>%Storage.Persistent</Type>
}

}
