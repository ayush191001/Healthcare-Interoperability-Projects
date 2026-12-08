/// Phase 2: ORU^R01 lab-result processing.
///
/// Naming note (continuing the convention already used by AD01/AD03/AD08): those names
/// are "AD" (from the HL7 message type "ADT") plus the two-digit trigger event number
/// (A01 -> 01, A03 -> 03, A08 -> 08). An ORU^R01 message's type is "ORU" and its trigger
/// event is "R01", so by the same rule this class is "OR01" ("OR" from ORU + "01" from R01).
///
/// What an ORU^R01 message is: a lab/diagnostic system sends one of these for every
/// result it reports. It carries, after the usual MSH/PID(/PV1): one OBR segment
/// describing the *order* (what test, which accession/order numbers, when, and its
/// overall result status), followed by one or more OBX segments, each carrying a single
/// *result value* (e.g. one OBX for white blood cell count, another for hemoglobin).
///
/// This maps naturally onto three FHIR resources, created in this order because each
/// later one references the one(s) before it:
///   1. ServiceRequest  - the order itself (built from OBR).
///   2. Observation      - one per OBX (built in a loop).
///   3. DiagnosticReport - the "cover sheet" tying the ServiceRequest and all the
///                         Observations together (built last, because it needs their
///                         FHIR ids).
Class HOSPITAL.NewProduction.OR01 Extends Ens.BusinessProcessBPL
{

/// HL7 OBX-11 / OBR-25 result-status codes (F/P/C/...) map to FHIR's
/// Observation.status / DiagnosticReport.status codes. Both resources happen to use the
/// same three codes for these three HL7 values, which is why one mapping method covers
/// both.
ClassMethod MapResultStatus(pHL7Status As %String) As %String
{
    If pHL7Status = "F" Quit "final"
    If pHL7Status = "P" Quit "preliminary"
    If pHL7Status = "C" Quit "corrected"
    Quit "unknown"
}

/// HL7 table 0396 ("Coding System") identifies which code system an OBR-4/OBX-3 triplet's
/// third component uses. This harness only recognizes LOINC, under either of its two
/// common spellings ("L", the formal HL7 table 0396 value, and "LN", the informal alias
/// many real-world lab feeds use) - add more branches here as you encounter other coding
/// systems (e.g. "99zzz" local codes, SNOMED CT "SCT").
ClassMethod MapCodingSystem(pRawCode As %String) As %String
{
    If (pRawCode = "L") || (pRawCode = "LN") {
        Quit "http://loinc.org"
    }
    Quit "http://terminology.hl7.org/CodeSystem/v2-0396"
}

/// Parse an ORU^R01 message into everything needed to build the ServiceRequest, plus one
/// raw record per OBX (not yet FHIR JSON - that happens per-item inside the BPL loop,
/// via BuildObservation, once we know the ServiceRequest's FHIR id).
ClassMethod ParseORU01Message(
    message As EnsLib.HL7.Message,
    Output serviceRequestJSON As %String,
    Output obxRecords As %ListOfDataTypes,
    Output patientIdentifier As %String,
    Output visitNumber As %String,
    Output fillerOrderNumber As %String,
    Output reportCode As %String,
    Output reportDisplay As %String,
    Output reportCodeSystem As %String,
    Output observationDateTime As %String,
    Output resultStatusFHIR As %String,
    Output sendingApplication As %String,
    Output sendingFacility As %String,
    Output messageControlID As %String,
    Output messageType As %String
) As %Status
{
    Set tSC = $$$OK
    Set obxRecords = ##class(%ListOfDataTypes).%New()

    Set hl7Text = message.OutputToString("", "", .tSC, "")
    Quit:$$$ISERR(tSC) tSC
    Set hl7Text = $REPLACE(hl7Text, $CHAR(13,10), $CHAR(13))

    Set msh = ""
    Set pid = ""
    Set pv1 = ""
    Set obr = ""
    Set tObxCount = 0

    For i = 1:1:$LENGTH(hl7Text, $CHAR(13)) {
        Set segment = $PIECE(hl7Text, $CHAR(13), i)
        Set segmentName = $PIECE(segment, "|", 1)

        If segmentName = "MSH" {
            Set msh = segment
        } ElseIf segmentName = "PID" {
            Set pid = segment
        } ElseIf segmentName = "PV1" {
            Set pv1 = segment
        } ElseIf segmentName = "OBR" {
            Set obr = segment
        } ElseIf segmentName = "OBX" {
            Set tObxCount = tObxCount + 1
            Set tObxSegment(tObxCount) = segment
        }
    }

    If msh = "" {
        Quit $$$ERROR($$$GeneralError, "MSH segment is missing")
    }
    If pid = "" {
        Quit $$$ERROR($$$GeneralError, "PID segment is missing")
    }
    If obr = "" {
        Quit $$$ERROR($$$GeneralError, "OBR segment is missing")
    }
    If tObxCount = 0 {
        Quit $$$ERROR($$$GeneralError, "At least one OBX segment is required")
    }

    // MSH
    Set sendingApplication = $PIECE(msh, "|", 3)
    Set sendingFacility = $PIECE(msh, "|", 4)
    Set messageType = $PIECE(msh, "|", 9)
    Set messageControlID = $PIECE(msh, "|", 10)

    If ($PIECE(messageType, "^", 1) '= "ORU") || ($PIECE(messageType, "^", 2) '= "R01") {
        Quit $$$ERROR($$$GeneralError, "Expected ORU R01 message")
    }
    If sendingApplication = "" {
        Quit $$$ERROR($$$GeneralError, "MSH-3 Sending Application is missing")
    }
    If sendingFacility = "" {
        Quit $$$ERROR($$$GeneralError, "MSH-4 Sending Facility is missing")
    }
    If messageControlID = "" {
        Quit $$$ERROR($$$GeneralError, "MSH-10 Message Control ID is missing")
    }

    // PID-3 patient identifier
    Set patientIdentifier = $PIECE($PIECE(pid, "|", 4), "^", 1)
    If patientIdentifier = "" {
        Quit $$$ERROR($$$GeneralError, "PID-3 Patient Identifier is missing")
    }

    // PV1-19 visit number (optional - an ORU result is not always tied to an inpatient visit)
    Set visitNumber = ""
    If pv1 '= "" {
        Set visitNumber = $PIECE(pv1, "|", 20)
    }

    // OBR-2/3 order numbers, OBR-4 universal service ID, OBR-7 observation time, OBR-25 result status
    Set placerOrderNumber = $PIECE(obr, "|", 3)
    Set fillerOrderNumber = $PIECE(obr, "|", 4)
    Set universalServiceID = $PIECE(obr, "|", 5)
    Set observationDateTimeRaw = $PIECE(obr, "|", 8)
    Set resultStatusRaw = $PIECE(obr, "|", 26)

    If fillerOrderNumber = "" {
        Quit $$$ERROR($$$GeneralError, "OBR-3 Filler Order Number is missing")
    }
    If universalServiceID = "" {
        Quit $$$ERROR($$$GeneralError, "OBR-4 Universal Service ID is missing")
    }
    If observationDateTimeRaw = "" {
        Quit $$$ERROR($$$GeneralError, "OBR-7 Observation Date/Time is missing")
    }
    If resultStatusRaw = "" {
        Quit $$$ERROR($$$GeneralError, "OBR-25 Result Status is missing")
    }

    Set reportCode = $PIECE(universalServiceID, "^", 1)
    Set reportDisplay = $PIECE(universalServiceID, "^", 2)
    Set reportCodeSystem = ..MapCodingSystem($PIECE(universalServiceID, "^", 3))
    Set resultStatusFHIR = ..MapResultStatus(resultStatusRaw)

    Set tSC = ##class(HOSPITAL.NewProduction.FHIRTimeUtils).ConvertHL7ToFHIRDateTime(observationDateTimeRaw, .observationDateTime)
    Quit:$$$ISERR(tSC) tSC

    // Build the ServiceRequest JSON now - it only needs OBR-level data.
    Set tServiceRequest = ##class(%DynamicObject).%New()
    Set tServiceRequest.resourceType = "ServiceRequest"
    Set tServiceRequest.status = "completed"
    Set tServiceRequest.intent = "order"

    Set tIdentifier = ##class(%DynamicObject).%New()
    Set tIdentifier.system = "https://hospital.example/filler-order-number"
    Set tIdentifier.value = fillerOrderNumber
    Set tIdentifiers = ##class(%DynamicArray).%New()
    Do tIdentifiers.%Push(tIdentifier)
    Set tServiceRequest.identifier = tIdentifiers

    Set tCoding = ##class(%DynamicObject).%New()
    Set tCoding.system = reportCodeSystem
    Set tCoding.code = reportCode
    Set tCoding.display = reportDisplay
    Set tCodings = ##class(%DynamicArray).%New()
    Do tCodings.%Push(tCoding)
    Set tCode = ##class(%DynamicObject).%New()
    Set tCode.coding = tCodings
    Set tCode.text = reportDisplay
    Set tServiceRequest.code = tCode

    Set tSubjectIdentifier = ##class(%DynamicObject).%New()
    Set tSubjectIdentifier.system = "https://hospital.example/mrn"
    Set tSubjectIdentifier.value = patientIdentifier
    Set tSubject = ##class(%DynamicObject).%New()
    Set tSubject.identifier = tSubjectIdentifier
    Set tServiceRequest.subject = tSubject

    If visitNumber '= "" {
        Set tEncounterIdentifier = ##class(%DynamicObject).%New()
        Set tEncounterIdentifier.system = "https://hospital.example/visit-number"
        Set tEncounterIdentifier.value = visitNumber
        Set tEncounter = ##class(%DynamicObject).%New()
        Set tEncounter.identifier = tEncounterIdentifier
        Set tServiceRequest.encounter = tEncounter
    }

    Set tServiceRequest.authoredOn = observationDateTime

    Set serviceRequestJSON = tServiceRequest.%ToJSON()

    // Validate each OBX and pack its raw fields into one $C(1)-delimited record per
    // item of obxRecords. (A %ListOfDataTypes is a BPL-friendly collection type that
    // <foreach> can iterate directly; it cannot hold %DynamicObject, which is why the
    // actual Observation JSON is built later, per item, inside the loop.)
    For n = 1:1:tObxCount {
        Set obx = tObxSegment(n)
        Set tSetID = $PIECE(obx, "|", 2)
        Set tValueType = $PIECE(obx, "|", 3)
        Set tObsCodeRaw = $PIECE(obx, "|", 4)
        Set tObsValue = $PIECE(obx, "|", 6)
        Set tObsUnits = $PIECE(obx, "|", 7)
        Set tObsRefRange = $PIECE(obx, "|", 8)
        Set tObsAbnormalFlag = $PIECE(obx, "|", 9)
        Set tObsResultStatusRaw = $PIECE(obx, "|", 12)
        Set tObsDateTime = $PIECE(obx, "|", 15)

        // NOTE: a bare "Quit" here (no argument) breaks only this FOR loop - that is
        // intentional, so the loop stops at the first bad OBX. "Quit <value>" is never
        // used inside this loop: in ObjectScript that would exit the loop too (not the
        // method), silently discarding the error instead of returning it to the caller.
        // tObxError is checked, and the method actually QUITs with the error, only after
        // the loop has ended.
        Set tObxError = ""
        If tSetID = "" {
            Set tObxError = "OBX segment "_n_" is missing OBX-1 Set ID"
        } ElseIf tObsCodeRaw = "" {
            Set tObxError = "OBX segment "_n_" is missing OBX-3 Observation Identifier"
        } ElseIf tObsValue = "" {
            Set tObxError = "OBX segment "_n_" is missing OBX-5 Observation Value"
        } ElseIf tObsResultStatusRaw = "" {
            Set tObxError = "OBX segment "_n_" is missing OBX-11 Result Status"
        } ElseIf tObsDateTime = "" {
            Set tObxError = "OBX segment "_n_" is missing OBX-14 Date/Time of the Observation"
        }
        If tObxError '= "" {
            Quit
        }

        Set tRecord = tSetID_$CHAR(1)_tValueType_$CHAR(1)_tObsCodeRaw_$CHAR(1)_tObsValue_$CHAR(1)_
                      tObsUnits_$CHAR(1)_tObsRefRange_$CHAR(1)_tObsAbnormalFlag_$CHAR(1)_
                      tObsResultStatusRaw_$CHAR(1)_tObsDateTime
        Do obxRecords.Insert(tRecord)
    }

    If $GET(tObxError) '= "" {
        Quit $$$ERROR($$$GeneralError, tObxError)
    }

    Quit $$$OK
}

/// Build one Observation resource from a single $C(1)-delimited OBX record (see
/// ParseORU01Message). pServiceRequestReference is a literal reference, e.g.
/// "ServiceRequest/1234", already resolved from that resource's own Location header.
ClassMethod BuildObservation(
    pFillerOrderNumber As %String,
    pPatientIdentifier As %String,
    pVisitNumber As %String,
    pServiceRequestReference As %String,
    pObxRecord As %String,
    Output pObservationJSON As %String
) As %Status
{
    Set tSetID = $PIECE(pObxRecord, $CHAR(1), 1)
    Set tValueType = $PIECE(pObxRecord, $CHAR(1), 2)
    Set tObsCodeRaw = $PIECE(pObxRecord, $CHAR(1), 3)
    Set tObsValue = $PIECE(pObxRecord, $CHAR(1), 4)
    Set tObsUnits = $PIECE(pObxRecord, $CHAR(1), 5)
    Set tObsRefRange = $PIECE(pObxRecord, $CHAR(1), 6)
    Set tObsAbnormalFlag = $PIECE(pObxRecord, $CHAR(1), 7)
    Set tObsResultStatusRaw = $PIECE(pObxRecord, $CHAR(1), 8)
    Set tObsDateTimeRaw = $PIECE(pObxRecord, $CHAR(1), 9)

    Set tCode = $PIECE(tObsCodeRaw, "^", 1)
    Set tDisplay = $PIECE(tObsCodeRaw, "^", 2)
    Set tCodeSystem = ##class(HOSPITAL.NewProduction.OR01).MapCodingSystem($PIECE(tObsCodeRaw, "^", 3))
    Set tStatusFHIR = ##class(HOSPITAL.NewProduction.OR01).MapResultStatus(tObsResultStatusRaw)

    Set tSC = ##class(HOSPITAL.NewProduction.FHIRTimeUtils).ConvertHL7ToFHIRDateTime(tObsDateTimeRaw, .tFHIRDateTime)
    Quit:$$$ISERR(tSC) tSC

    Set tObservation = ##class(%DynamicObject).%New()
    Set tObservation.resourceType = "Observation"
    Set tObservation.status = tStatusFHIR

    // Identifier: unique per order + OBX set ID, so a conditional-create on this
    // resource is naturally idempotent even if this OBX were ever reprocessed.
    Set tIdentifier = ##class(%DynamicObject).%New()
    Set tIdentifier.system = "https://hospital.example/filler-order-number-obx"
    Set tIdentifier.value = pFillerOrderNumber_"-"_tSetID
    Set tIdentifiers = ##class(%DynamicArray).%New()
    Do tIdentifiers.%Push(tIdentifier)
    Set tObservation.identifier = tIdentifiers

    Set tCoding = ##class(%DynamicObject).%New()
    Set tCoding.system = tCodeSystem
    Set tCoding.code = tCode
    Set tCoding.display = tDisplay
    Set tCodings = ##class(%DynamicArray).%New()
    Do tCodings.%Push(tCoding)
    Set tCodeObj = ##class(%DynamicObject).%New()
    Set tCodeObj.coding = tCodings
    Set tCodeObj.text = tDisplay
    Set tObservation.code = tCodeObj

    Set tSubjectIdentifier = ##class(%DynamicObject).%New()
    Set tSubjectIdentifier.system = "https://hospital.example/mrn"
    Set tSubjectIdentifier.value = pPatientIdentifier
    Set tSubject = ##class(%DynamicObject).%New()
    Set tSubject.identifier = tSubjectIdentifier
    Set tObservation.subject = tSubject

    If pVisitNumber '= "" {
        Set tEncounterIdentifier = ##class(%DynamicObject).%New()
        Set tEncounterIdentifier.system = "https://hospital.example/visit-number"
        Set tEncounterIdentifier.value = pVisitNumber
        Set tEncounter = ##class(%DynamicObject).%New()
        Set tEncounter.identifier = tEncounterIdentifier
        Set tObservation.encounter = tEncounter
    }

    Set tBasedOnRef = ##class(%DynamicObject).%New()
    Set tBasedOnRef.reference = pServiceRequestReference
    Set tBasedOnArray = ##class(%DynamicArray).%New()
    Do tBasedOnArray.%Push(tBasedOnRef)
    Set tObservation.basedOn = tBasedOnArray

    // This harness only distinguishes numeric (NM) results from everything else
    // (treated as a plain string). Add more OBX-2 value-type branches (e.g. "CE" coded
    // entries, "DT" dates) here as real feeds need them.
    If tValueType = "NM" {
        Set tQuantity = ##class(%DynamicObject).%New()
        Set tQuantity.value = +tObsValue
        Set tQuantity.unit = tObsUnits
        Set tQuantity.system = "http://unitsofmeasure.org"
        Set tQuantity.code = tObsUnits
        Set tObservation.valueQuantity = tQuantity
    } Else {
        Set tObservation.valueString = tObsValue
    }

    If tObsRefRange '= "" {
        Set tRange = ##class(%DynamicObject).%New()
        Set tRange.text = tObsRefRange
        Set tRanges = ##class(%DynamicArray).%New()
        Do tRanges.%Push(tRange)
        Set tObservation.referenceRange = tRanges
    }

    If tObsAbnormalFlag '= "" {
        Set tInterpCoding = ##class(%DynamicObject).%New()
        Set tInterpCoding.system = "http://terminology.hl7.org/CodeSystem/v3-ObservationInterpretation"
        Set tInterpCoding.code = tObsAbnormalFlag
        Set tInterpCodings = ##class(%DynamicArray).%New()
        Do tInterpCodings.%Push(tInterpCoding)
        Set tInterp = ##class(%DynamicObject).%New()
        Set tInterp.coding = tInterpCodings
        Set tInterps = ##class(%DynamicArray).%New()
        Do tInterps.%Push(tInterp)
        Set tObservation.interpretation = tInterps
    }

    Set tObservation.effectiveDateTime = tFHIRDateTime
    Set tObservation.issued = tFHIRDateTime

    Set pObservationJSON = tObservation.%ToJSON()
    Quit $$$OK
}

/// Build the DiagnosticReport once the ServiceRequest and every Observation have been
/// created and their FHIR ids are known.
ClassMethod BuildDiagnosticReport(
    pFillerOrderNumber As %String,
    pPatientIdentifier As %String,
    pVisitNumber As %String,
    pReportCode As %String,
    pReportDisplay As %String,
    pReportCodeSystem As %String,
    pObservationDateTime As %String,
    pResultStatusFHIR As %String,
    pServiceRequestReference As %String,
    pObservationReferences As %ListOfDataTypes,
    Output pDiagnosticReportJSON As %String
) As %Status
{
    Set tReport = ##class(%DynamicObject).%New()
    Set tReport.resourceType = "DiagnosticReport"
    Set tReport.status = pResultStatusFHIR

    Set tIdentifier = ##class(%DynamicObject).%New()
    Set tIdentifier.system = "https://hospital.example/filler-order-number"
    Set tIdentifier.value = pFillerOrderNumber
    Set tIdentifiers = ##class(%DynamicArray).%New()
    Do tIdentifiers.%Push(tIdentifier)
    Set tReport.identifier = tIdentifiers

    Set tBasedOnRef = ##class(%DynamicObject).%New()
    Set tBasedOnRef.reference = pServiceRequestReference
    Set tBasedOnArray = ##class(%DynamicArray).%New()
    Do tBasedOnArray.%Push(tBasedOnRef)
    Set tReport.basedOn = tBasedOnArray

    Set tCoding = ##class(%DynamicObject).%New()
    Set tCoding.system = pReportCodeSystem
    Set tCoding.code = pReportCode
    Set tCoding.display = pReportDisplay
    Set tCodings = ##class(%DynamicArray).%New()
    Do tCodings.%Push(tCoding)
    Set tCode = ##class(%DynamicObject).%New()
    Set tCode.coding = tCodings
    Set tCode.text = pReportDisplay
    Set tReport.code = tCode

    Set tSubjectIdentifier = ##class(%DynamicObject).%New()
    Set tSubjectIdentifier.system = "https://hospital.example/mrn"
    Set tSubjectIdentifier.value = pPatientIdentifier
    Set tSubject = ##class(%DynamicObject).%New()
    Set tSubject.identifier = tSubjectIdentifier
    Set tReport.subject = tSubject

    If pVisitNumber '= "" {
        Set tEncounterIdentifier = ##class(%DynamicObject).%New()
        Set tEncounterIdentifier.system = "https://hospital.example/visit-number"
        Set tEncounterIdentifier.value = pVisitNumber
        Set tEncounter = ##class(%DynamicObject).%New()
        Set tEncounter.identifier = tEncounterIdentifier
        Set tReport.encounter = tEncounter
    }

    Set tReport.effectiveDateTime = pObservationDateTime
    Set tReport.issued = pObservationDateTime

    Set tResults = ##class(%DynamicArray).%New()
    For i = 1:1:pObservationReferences.Count() {
        Set tResultRef = ##class(%DynamicObject).%New()
        Set tResultRef.reference = pObservationReferences.GetAt(i)
        Do tResults.%Push(tResultRef)
    }
    Set tReport.result = tResults

    Set pDiagnosticReportJSON = tReport.%ToJSON()
    Quit $$$OK
}

/// BPL Definition
XData BPL [ XMLNamespace = "http://www.intersystems.com/bpl" ]
{
<process language='objectscript'
         request='EnsLib.HL7.Message'
         response='Ens.Response'
         height='2000'
         width='2000'>

    <context>

        <property name="PatientIdentifier" type="%String"/>
        <property name="VisitNumber" type="%String"/>
        <property name="FillerOrderNumber" type="%String"/>
        <property name="ReportCode" type="%String"/>
        <property name="ReportDisplay" type="%String"/>
        <property name="ReportCodeSystem" type="%String"/>
        <property name="ObservationDateTime" type="%String"/>
        <property name="ResultStatusFHIR" type="%String"/>
        <property name="MessageControlID" type="%String"/>

        <property name="ServiceRequestJSON" type="%String">
            <parameters><parameter name="MAXLEN" value="32000"/></parameters>
        </property>
        <property name="ServiceRequestLocation" type="%String">
            <parameters><parameter name="MAXLEN" value="2048"/></parameters>
        </property>
        <property name="ServiceRequestReference" type="%String"/>

        <property name="ObxRecords" type="%ListOfDataTypes"/>
        <property name="ObxIndex" type="%Integer"/>
        <property name="CurrentObxRecord" type="%String">
            <parameters><parameter name="MAXLEN" value="2000"/></parameters>
        </property>
        <property name="CurrentObservationJSON" type="%String">
            <parameters><parameter name="MAXLEN" value="32000"/></parameters>
        </property>
        <property name="CurrentObservationLocation" type="%String">
            <parameters><parameter name="MAXLEN" value="2048"/></parameters>
        </property>
        <property name="ObservationReferences" type="%ListOfDataTypes"/>

        <property name="DiagnosticReportJSON" type="%String">
            <parameters><parameter name="MAXLEN" value="32000"/></parameters>
        </property>

        <property name="RegistryID" type="%String"/>
        <property name="IsDuplicate" type="%Boolean"/>
        <property name="DuplicateStatus" type="%String"/>

    </context>

    <sequence xend='300' yend='300'>
    <scope>
    <sequence>

        <code name="ParseAndValidateORU01">
            <![CDATA[
                SET tSC = ##class(HOSPITAL.NewProduction.OR01).ParseORU01Message(
                    request,
                    .serviceRequestJSON,
                    .obxRecords,
                    .patientIdentifier,
                    .visitNumber,
                    .fillerOrderNumber,
                    .reportCode,
                    .reportDisplay,
                    .reportCodeSystem,
                    .observationDateTime,
                    .resultStatusFHIR,
                    .sendingApplication,
                    .sendingFacility,
                    .messageControlID,
                    .messageType
                )
                IF $$$ISERR(tSC) {
                    SET status = tSC
                    QUIT
                }

                SET context.PatientIdentifier = patientIdentifier
                SET context.VisitNumber = visitNumber
                SET context.FillerOrderNumber = fillerOrderNumber
                SET context.ReportCode = reportCode
                SET context.ReportDisplay = reportDisplay
                SET context.ReportCodeSystem = reportCodeSystem
                SET context.ObservationDateTime = observationDateTime
                SET context.ResultStatusFHIR = resultStatusFHIR
                SET context.MessageControlID = messageControlID
                SET context.ServiceRequestJSON = serviceRequestJSON
                SET context.ObxRecords = obxRecords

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

        <trace value='"ORU R01 validated; ControlID="_context.MessageControlID_" FillerOrderNumber="_context.FillerOrderNumber'/>

        <trace value='"Posting ServiceRequest for order "_context.FillerOrderNumber'/>

        <call name="PostServiceRequest" target="FHIRServiceRequestOperation" async="0">
            <request type="HOSPITAL.NewProduction.FHIRServiceRequestRequest">
                <assign property="callrequest.ServiceRequestJSON" value="context.ServiceRequestJSON"/>
            </request>
            <response type="HOSPITAL.NewProduction.FHIRServiceRequestResponse">
                <assign property="context.ServiceRequestLocation" value="callresponse.ResourceLocation"/>
            </response>
        </call>

        <code name="ResolveServiceRequestReference">
            <![CDATA[
                SET tID = ##class(HOSPITAL.NewProduction.FHIRTimeUtils).ExtractFHIRId(context.ServiceRequestLocation,"ServiceRequest")
                IF tID = "" {
                    SET status = $$$ERROR($$$GeneralError,"Could not resolve ServiceRequest FHIR id from Location header")
                    QUIT
                }
                SET context.ServiceRequestReference = "ServiceRequest/"_tID
                SET context.ObservationReferences = ##class(%ListOfDataTypes).%New()
            ]]>
        </code>

        <trace value='"ServiceRequest created: "_context.ServiceRequestReference'/>

        <code name="InitObxLoop">
            <![CDATA[
                // Replaces <foreach>: its "key" variable (k) turned out NOT to be a plain
                // ObjectScript local reachable from a nested <code> activity's CDATA (that
                // was my mistaken assumption last round) - it crashed at runtime with
                // <UNDEFINED> *k even though it compiled cleanly. A <while> driven by a
                // context-tracked index avoids that guesswork entirely: it uses the exact
                // same "context.property" referencing style already proven correct by the
                // <if condition='context.IsDuplicate=0'> check just above, which both
                // compiled AND ran correctly on the real IRIS instance.
                SET context.ObxIndex = 0
            ]]>
        </code>

        <while condition='context.ObxIndex &lt; context.ObxRecords.Count()'>
        <sequence>

            <code name="PrepareObservation">
                <![CDATA[
                    SET context.ObxIndex = context.ObxIndex + 1
                    SET context.CurrentObxRecord = context.ObxRecords.GetAt(context.ObxIndex)
                    SET tSC = ##class(HOSPITAL.NewProduction.OR01).BuildObservation(
                        context.FillerOrderNumber,
                        context.PatientIdentifier,
                        context.VisitNumber,
                        context.ServiceRequestReference,
                        context.CurrentObxRecord,
                        .observationJSON
                    )
                    IF $$$ISERR(tSC) {
                        SET status = tSC
                        QUIT
                    }
                    SET context.CurrentObservationJSON = observationJSON
                ]]>
            </code>

            <call name="PostObservation" target="FHIRObservationOperation" async="0">
                <request type="HOSPITAL.NewProduction.FHIRObservationRequest">
                    <assign property="callrequest.ObservationJSON" value="context.CurrentObservationJSON"/>
                </request>
                <response type="HOSPITAL.NewProduction.FHIRObservationResponse">
                    <assign property="context.CurrentObservationLocation" value="callresponse.ResourceLocation"/>
                </response>
            </call>

            <code name="RecordObservationReference">
                <![CDATA[
                    SET tObsID = ##class(HOSPITAL.NewProduction.FHIRTimeUtils).ExtractFHIRId(context.CurrentObservationLocation,"Observation")
                    IF tObsID = "" {
                        SET status = $$$ERROR($$$GeneralError,"Could not resolve Observation FHIR id from Location header")
                        QUIT
                    }
                    DO context.ObservationReferences.Insert("Observation/"_tObsID)
                ]]>
            </code>

            <trace value='"Observation created: "_context.CurrentObservationLocation'/>

        </sequence>
        </while>

        <code name="PrepareDiagnosticReport">
            <![CDATA[
                SET tSC = ##class(HOSPITAL.NewProduction.OR01).BuildDiagnosticReport(
                    context.FillerOrderNumber,
                    context.PatientIdentifier,
                    context.VisitNumber,
                    context.ReportCode,
                    context.ReportDisplay,
                    context.ReportCodeSystem,
                    context.ObservationDateTime,
                    context.ResultStatusFHIR,
                    context.ServiceRequestReference,
                    context.ObservationReferences,
                    .diagnosticReportJSON
                )
                IF $$$ISERR(tSC) {
                    SET status = tSC
                    QUIT
                }
                SET context.DiagnosticReportJSON = diagnosticReportJSON
            ]]>
        </code>

        <call name="PostDiagnosticReport" target="FHIRDiagnosticReportOperation" async="0">
            <request type="HOSPITAL.NewProduction.FHIRDiagnosticReportRequest">
                <assign property="callrequest.DiagnosticReportJSON" value="context.DiagnosticReportJSON"/>
            </request>
            <response type="HOSPITAL.NewProduction.FHIRDiagnosticReportResponse">
            </response>
        </call>

        <trace value='"DiagnosticReport created for order "_context.FillerOrderNumber'/>

        <code name="MarkORU01Completed">
            <![CDATA[
                SET tSC = ##class(HOSPITAL.NewProduction.MessageRegistry).CompleteMessage(context.RegistryID)
                IF $$$ISERR(tSC) {
                    SET status = tSC
                    QUIT
                }
            ]]>
        </code>

        <trace value='"ORU R01 message registry marked COMPLETED; ID="_context.RegistryID'/>

        </sequence>
        </true>
        <false>
            <trace value='"Duplicate ORU R01 ignored; registry ID="_context.RegistryID_" existing status="_context.DuplicateStatus'/>
        </false>
        </if>

    </sequence>
    <faulthandlers>
    <catchall>
        <code name="MarkORU01Failed">
            <![CDATA[
                SET tError = ..%Context.%LastError
                SET tErrorText = $System.Status.GetOneStatusText(tError)
                SET tSC = ##class(HOSPITAL.NewProduction.MessageRegistry).FailMessage(context.RegistryID,tErrorText)

                // Phase 3: additive structured exception record (does not replace the
                // FailMessage/alert above, which still run exactly as before).
                // Bugfix: this fault handler now wraps the ENTIRE process body, including
                // the initial parse/validate step, so these context properties may still
                // be unset if the failure happened before ParseAndValidateORU01 finished
                // (this is exactly the case that was previously silent: e.g. missing OBX-5).
                SET tCorrelation = ##class(%DynamicObject).%New()
                SET tCorrelation.patientIdentifier = context.PatientIdentifier
                SET tCorrelation.visitNumber = context.VisitNumber
                SET tCorrelation.fillerOrderNumber = context.FillerOrderNumber
                SET tSC2 = ##class(HOSPITAL.NewProduction.IntegrationException).RaiseException(
                    "HOSPITAL.NewProduction.OR01",
                    context.RegistryID,
                    context.MessageControlID,
                    "ORU^R01",
                    ##class(HOSPITAL.NewProduction.IntegrationException).ClassifyReasonFromText(tErrorText),
                    tErrorText,
                    tCorrelation.%ToJSON()
                )

                SET status = tError
            ]]>
        </code>
        <trace value='"ORU R01 processing failed; registry ID="_context.RegistryID_" error="_$System.Status.GetOneStatusText(..%Context.%LastError)'/>
        <alert value='"ORU R01 processing failed; registry ID="_context.RegistryID_" error="_$System.Status.GetOneStatusText(..%Context.%LastError)'/>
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
