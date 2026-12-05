/// Shared HTTP send-with-retry helper for FHIR Business Operations.
///
/// Why this exists (Phase 2 "hardened HTTP error/retry handling"):
/// The original FHIRPatientOperation/FHIREncounterOperation send exactly once and fail
/// immediately on any error. That is fine for a genuine validation problem (HTTP 400,
/// 404, etc.) but wrong for a *transient* problem — a momentary network blip, or the
/// FHIR server returning 503 because it is briefly overloaded. Retrying a handful of
/// times with a short, increasing delay (exponential backoff) fixes most transient
/// failures without any human involvement, while a real/permanent failure still comes
/// back as an error after the retries are exhausted, exactly as before.
///
/// Retrying is only safe because every caller of this method uses a FHIR *conditional
/// create* (the "If-None-Exist" header) or an idempotent PUT — sending the same request
/// twice never creates a duplicate resource. Never wrap a non-idempotent call (e.g. a
/// plain POST with no conditional-create) in blind retry logic; you would risk creating
/// the resource twice.
Class HOSPITAL.NewProduction.FHIRRetryUtils
{

/// HTTP response statuses worth retrying: 429 (rate limited), and the 5xx statuses that
/// usually mean the server is temporarily unavailable rather than permanently rejecting
/// the request. 501 (Not Implemented) is deliberately excluded — retrying it can never
/// succeed.
ClassMethod IsRetryableStatus(pStatusCode As %Integer) As %Boolean
{
    Quit (pStatusCode = 429) || (pStatusCode = 502) || (pStatusCode = 503) || (pStatusCode = 504)
}

/// Send one HTTP request through the given outbound adapter, retrying up to
/// pMaxAttempts times (default 3, i.e. up to 2 retries after the first attempt) when the
/// failure looks transient:
///   - a transport-level error (connection refused, DNS failure, timeout) — SendFormDataArray
///     itself returns a bad %Status in this case, before any HTTP response exists.
///   - an HTTP response with a retryable status code (see IsRetryableStatus).
/// Backoff is 1s, 2s, 4s, ... (doubling each attempt), capped at 8s, via HANG.
/// A non-retryable failure (e.g. HTTP 400/404/422, or a malformed request) returns on
/// the very first attempt with no delay, exactly as a single direct call would.
ClassMethod SendWithRetry(
    pAdapter As EnsLib.HTTP.OutboundAdapter,
    pMethod As %String,
    pHttpRequest As %Net.HttpRequest,
    pURL As %String,
    Output pHttpResponse As %Net.HttpResponse,
    pOperationLabel As %String = "",
    pMaxAttempts As %Integer = 3
) As %Status
{
    Set pHttpResponse = $$$NULLOREF
    Set tSC = $$$OK
    Set tDelay = 1

    For tAttempt = 1:1:pMaxAttempts {
        Set tData = ""
        Set tSC = pAdapter.SendFormDataArray(.pHttpResponse, pMethod, pHttpRequest, "", .tData, pURL)

        If $$$ISERR(tSC) {
            // Transport-level failure (no HTTP response at all). Retryable.
            If tAttempt < pMaxAttempts {
                Do ##class(%SYS.System).WriteToConsoleLog(
                    "FHIRRetryUtils: "_pOperationLabel_" transport error on attempt "_tAttempt_"/"_pMaxAttempts_
                    "; retrying in "_tDelay_"s: "_$System.Status.GetOneStatusText(tSC)
                )
                HANG tDelay
                Set tDelay = $SELECT(tDelay*2 > 8: 8, 1: tDelay*2)
                Continue
            }
            Quit
        }

        If '$IsObject(pHttpResponse) {
            Set tSC = $$$ERROR($$$GeneralError, pOperationLabel_": HTTP request returned no response object")
            Quit
        }

        If ..IsRetryableStatus(pHttpResponse.StatusCode) {
            If tAttempt < pMaxAttempts {
                Do ##class(%SYS.System).WriteToConsoleLog(
                    "FHIRRetryUtils: "_pOperationLabel_" got retryable HTTP "_pHttpResponse.StatusCode_
                    " on attempt "_tAttempt_"/"_pMaxAttempts_"; retrying in "_tDelay_"s"
                )
                HANG tDelay
                Set tDelay = $SELECT(tDelay*2 > 8: 8, 1: tDelay*2)
                Continue
            }
        }

        // Success, or a non-retryable status/failure — stop here either way.
        Quit
    }

    Quit tSC
}

}
