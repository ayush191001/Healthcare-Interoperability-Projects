# IHIP Excel HL7 Test Harness

A single-message MLLP sender for IHIP_HL7_Test_Harness.xlsm's "HL7 Input" sheet, as an
Excel/VBA alternative to `tools/hl7-sender/Send-HL7.ps1` for people who'd rather paste a
message into a cell and click a button than run PowerShell from a prompt.

## What was actually wrong

The macro behind the workbook's button (`Module1.SendHL7`) is currently an **empty stub**:

```vb
Sub SendHL7()

End Sub
```

The Setup sheet's step 4 ("import the companion SendHL7.bas module") was never completed —
so clicking the button does nothing, and the error text sitting in `A23`
("Exception calling 'Read' with '3' argument(s)'... forcibly closed by the remote host") is
stale/sample text, not live output from this workbook.

`SendHL7.bas` in this folder is that missing module.

## Install

1. Open the workbook in Excel, **Alt+F11** to open the VBA editor.
2. Right-click `Module1` in the Project pane and remove it (it only has the empty stub) — or
   just overwrite its contents with this file's code.
3. **File > Import File...**, select `SendHL7.bas`.
4. Close the VBA editor, enable macros if prompted.
5. Right-click the existing button (or add one: Developer > Insert > Button, Form Control) >
   **Assign Macro** > `SendHL7`.
6. Click the button with a message in `A10`.

## How it works

Pure VBA over raw Winsock (`ws2_32.dll`) — no PowerShell shell-out, no extra references, no
ActiveX Winsock control. It:

1. Reads host (`B4`), port (`B5`) and the full HL7 message (`A10`).
2. Normalizes segment separators to a bare CR (`\r`), matching `Send-HL7.ps1`'s convention —
   whatever line endings you pasted into the cell (LF, CRLF, CR) are converted.
3. UTF-8 encodes the message (via `ADODB.Stream`, since VBA has no built-in UTF-8 codec) and
   wraps it as one MLLP frame: `VT (0x0B) + message + FS (0x1C) + CR (0x0D)`.
4. Opens a TCP socket, sends the frame, and reads until it sees a terminating `FS CR`.
5. Writes the decoded ACK — or a specific, readable error — to `A23`.

## Known limitation: numeric IPv4 only

`B4` must be a dotted IPv4 address (`127.0.0.1`, `192.168.1.50`, ...), **not** a hostname like
`localhost` or a DNS name. Hostname resolution was deliberately left out to keep the module
self-contained (no pointer-chasing through `HOSTENT` structs, which is the fragile part of
most VBA Winsock snippets). If you only have a hostname, resolve it once yourself
(`ping -n 1 <hostname>` or `nslookup <hostname>`) and paste the IP into `B4`.

## Reading the error messages

Unlike the stale generic .NET exception text that was in `A23`, this module distinguishes the
cases that actually matter for debugging an IRIS production:

| Error | Meaning |
|---|---|
| `connect() ... failed` | Nothing is listening on that host:port — IRIS production not running, or `ADT_TCP_Service` not enabled/wrong port. |
| `Connection closed ... before any ACK bytes were received` | IRIS accepted the TCP connection but closed it without responding — usually means the message was rejected at the transport/parse level (bad framing, unrecognized `MessageSchemaCategory`) before an ACK could be built. |
| `WSAECONNRESET/10054` | The remote forcibly reset the connection, typically while or after reading — check the Event Log for a parse exception, and that `ADT_TCP_Service`'s `StayConnected=0` isn't being double-handled (two reads after the single expected close). |
| `WSAETIMEDOUT/10060` | No ACK within 10s — production or service may be down, or stuck. |

In every case, IRIS Visual Trace and `MessageRegistry`/`AlertLog` (see
`docs/IHIP-ARCHITECTURE.md`) remain the authoritative source for whether the message actually
processed — an ACK only confirms transport-level receipt, never that FHIR processing
succeeded.

## Safety

Synthetic test data only — same caution as `tools/hl7-sender`. Do not point this at anything
other than a development/test IRIS instance.
