/// Shared HL7 timestamp -> FHIR dateTime conversion.
///
/// HL7 v2 timestamps (the "TS" data type) look like YYYYMMDD[HHMMSS][+/-ZZZZ] — a date,
/// an optional time, an optional explicit timezone. FHIR wants a dateTime in
/// YYYY-MM-DD[THH:MM:SS+ZZ:ZZ] form. This logic already existed once, inline, inside
/// FHIREncounterOperation.DischargeEncounter (for PV1-45 discharge time); it is pulled out
/// here, unchanged in behavior, so the new Phase 2 code (ServiceRequest.authoredOn,
/// Observation.effectiveDateTime, DiagnosticReport.effective/issued) can reuse it instead
/// of copy-pasting the same ~30 lines three more times. FHIREncounterOperation itself was
/// left as-is — it already works, so there is no reason to touch it.
Class HOSPITAL.NewProduction.FHIRTimeUtils
{

/// Convert an HL7 TS value to a FHIR dateTime string. A time-bearing value with no
/// explicit +/-ZZZZ timezone is assumed to be IST (+05:30) — the same default used
/// elsewhere in this repository.
ClassMethod ConvertHL7ToFHIRDateTime(pHL7Time As %String, Output pFHIRTime As %String) As %Status
{
    Set pFHIRTime = ""
    Set tCoreTime = pHL7Time
    Set tZone = ""

    If $LENGTH(pHL7Time) >= 13 {
        Set tTail = $EXTRACT(pHL7Time,*-4,*)
        If ($EXTRACT(tTail,1) = "+") || ($EXTRACT(tTail,1) = "-") {
            Set tZone = $EXTRACT(tTail,1)_$EXTRACT(tTail,2,3)_":"_$EXTRACT(tTail,4,5)
            Set tCoreTime = $EXTRACT(pHL7Time,1,*-5)
        }
    }

    If $FIND(tCoreTime,".") {
        Quit $$$ERROR($$$GeneralError, "Fractional seconds in an HL7 timestamp are not supported")
    }

    Set tTimeLength = $LENGTH(tCoreTime)
    If (tTimeLength '= 8) && (tTimeLength '= 10) && (tTimeLength '= 12) && (tTimeLength '= 14) {
        Quit $$$ERROR($$$GeneralError, "HL7 timestamp must contain YYYYMMDD, optional HHMMSS, and optional +/-ZZZZ")
    }
    If $TRANSLATE(tCoreTime,"0123456789","") '= "" {
        Quit $$$ERROR($$$GeneralError, "HL7 timestamp contains non-numeric date/time characters")
    }

    Set tYear = $EXTRACT(tCoreTime,1,4)
    Set tMonth = $EXTRACT(tCoreTime,5,6)
    Set tDay = $EXTRACT(tCoreTime,7,8)
    If (tMonth < 1) || (tMonth > 12) || (tDay < 1) || (tDay > 31) {
        Quit $$$ERROR($$$GeneralError, "HL7 timestamp contains an invalid month or day")
    }
    Set tFHIRTime = tYear_"-"_tMonth_"-"_tDay

    If tTimeLength > 8 {
        Set tHour = $EXTRACT(tCoreTime,9,10)
        Set tMinute = "00"
        Set tSecond = "00"
        If tTimeLength >= 12 Set tMinute = $EXTRACT(tCoreTime,11,12)
        If tTimeLength = 14 Set tSecond = $EXTRACT(tCoreTime,13,14)
        If (tHour > 23) || (tMinute > 59) || (tSecond > 59) {
            Quit $$$ERROR($$$GeneralError, "HL7 timestamp contains an invalid time")
        }

        If tZone = "" Set tZone = "+05:30"
        Set tZoneHour = $EXTRACT(tZone,2,3)
        Set tZoneMinute = $EXTRACT(tZone,5,6)
        If (tZoneHour > 14) || (tZoneMinute > 59) || ((tZoneHour = 14) && (tZoneMinute '= 0)) {
            Quit $$$ERROR($$$GeneralError, "HL7 timestamp contains an invalid timezone offset")
        }

        Set tFHIRTime = tFHIRTime_"T"_tHour_":"_tMinute_":"_tSecond_""_tZone
    } ElseIf (tZone '= "") {
        Quit $$$ERROR($$$GeneralError, "A timezone offset is not valid without a time component")
    }

    Set pFHIRTime = tFHIRTime
    Quit $$$OK
}

/// Extract the logical FHIR id of a resource from an HTTP Location header, e.g. turn
/// ".../baseR4/ServiceRequest/1234/_history/1" into "1234" given pResourceType="ServiceRequest".
ClassMethod ExtractFHIRId(pLocation As %String, pResourceType As %String) As %String
{
    Quit $PIECE($PIECE(pLocation,pResourceType_"/",2),"/",1)
}

}
