Attribute VB_Name = "SendHL7"
Option Explicit

' IHIP Excel HL7 Test Harness - MLLP sender
'
' Reads IRIS host/port from "HL7 Input"!B4:B5, the full HL7 message from A10,
' sends it as a single MLLP frame (VT + message + FS + CR) over a raw TCP
' socket via Winsock (ws2_32.dll), and writes the ACK (or a diagnostic error)
' to A23.
'
' Requires Excel 2010+ (VBA7). Host (B4) must be a dotted IPv4 address
' (e.g. 127.0.0.1) - hostname resolution is intentionally not implemented to
' keep this self-contained; resolve a hostname to an IP yourself first if
' needed (e.g. `ping -n 1 myhost` or `nslookup myhost`).
'
' To install: Alt+F11 -> File > Import File... > select this file.
' Then assign the SendHL7 macro to your button (Developer > Assign Macro).

' ---------- Winsock constants ----------
Private Const AF_INET As Long = 2
Private Const SOCK_STREAM As Long = 1
Private Const IPPROTO_TCP As Long = 6
Private Const SOL_SOCKET As Long = &HFFFF
Private Const SO_RCVTIMEO As Long = &H1006
Private Const SO_SNDTIMEO As Long = &H1005
Private Const INVALID_SOCKET As Long = -1
Private Const SOCKET_ERROR As Long = -1
Private Const RECV_TIMEOUT_MS As Long = 10000
Private Const SEND_TIMEOUT_MS As Long = 10000

Private Const VT As Byte = 11   ' 0x0B - MLLP start-of-block
Private Const FS As Byte = 28   ' 0x1C - MLLP end-of-block
Private Const CR As Byte = 13   ' 0x0D - MLLP trailing CR, and HL7 segment separator

' ---------- Winsock structures ----------
Private Type WSADATA
    wVersion As Integer
    wHighVersion As Integer
    szDescription(0 To 256) As Byte
    szSystemStatus(0 To 128) As Byte
    iMaxSockets As Integer
    iMaxUdpDg As Integer
    lpVendorInfo As LongPtr
End Type

Private Type SOCKADDR_IN
    sin_family As Integer
    sin_port As Integer
    sin_addr As Long
    sin_zero(1 To 8) As Byte
End Type

' ---------- Winsock API declarations (VBA7 / PtrSafe, 32- and 64-bit) ----------
Private Declare PtrSafe Function WSAStartup Lib "ws2_32.dll" (ByVal wVersionRequested As Integer, ByRef lpWSAData As WSADATA) As Long
Private Declare PtrSafe Function WSACleanup Lib "ws2_32.dll" () As Long
Private Declare PtrSafe Function WSAGetLastError Lib "ws2_32.dll" () As Long
Private Declare PtrSafe Function wsa_socket Lib "ws2_32.dll" Alias "socket" (ByVal af As Long, ByVal s_type As Long, ByVal protocol As Long) As LongPtr
Private Declare PtrSafe Function wsa_closesocket Lib "ws2_32.dll" Alias "closesocket" (ByVal s As LongPtr) As Long
Private Declare PtrSafe Function wsa_connect Lib "ws2_32.dll" Alias "connect" (ByVal s As LongPtr, ByRef name As SOCKADDR_IN, ByVal namelen As Long) As Long
Private Declare PtrSafe Function wsa_send Lib "ws2_32.dll" Alias "send" (ByVal s As LongPtr, ByRef buf As Byte, ByVal buf_len As Long, ByVal flags As Long) As Long
Private Declare PtrSafe Function wsa_recv Lib "ws2_32.dll" Alias "recv" (ByVal s As LongPtr, ByRef buf As Byte, ByVal buf_len As Long, ByVal flags As Long) As Long
Private Declare PtrSafe Function wsa_setsockopt Lib "ws2_32.dll" Alias "setsockopt" (ByVal s As LongPtr, ByVal level As Long, ByVal optname As Long, ByRef optval As Long, ByVal optlen As Long) As Long
Private Declare PtrSafe Function wsa_inet_addr Lib "ws2_32.dll" Alias "inet_addr" (ByVal cp As String) As Long
Private Declare PtrSafe Function wsa_htons Lib "ws2_32.dll" Alias "htons" (ByVal hostshort As Integer) As Integer

Public Sub SendHL7()

    Dim ws As Worksheet
    Set ws = ThisWorkbook.Worksheets("HL7 Input")

    Dim hostText As String, rawMessage As String
    Dim portValue As Long
    Dim s As LongPtr
    Dim wsaStarted As Boolean
    s = INVALID_SOCKET
    wsaStarted = False

    On Error GoTo ErrHandler

    hostText = Trim$(CStr(ws.Range("B4").Value))
    portValue = CLng(ws.Range("B5").Value)
    rawMessage = CStr(ws.Range("A10").Value)

    If hostText = "" Then Err.Raise vbObjectError + 1, , "IRIS Host (B4) is empty."
    If portValue <= 0 Or portValue > 65535 Then Err.Raise vbObjectError + 1, , "MLLP Port (B5) is not a valid port number."
    If Trim$(rawMessage) = "" Then Err.Raise vbObjectError + 1, , "HL7 Message (A10) is empty."
    If Left$(rawMessage, 4) <> "MSH|" Then Err.Raise vbObjectError + 1, , "A10 does not start with an MSH segment."

    ' --- Normalize segment separators to a bare CR, matching tools/hl7-sender/Send-HL7.ps1 ---
    Dim normalized As String
    normalized = Replace(rawMessage, vbCrLf, Chr$(CR))
    normalized = Replace(normalized, vbLf, Chr$(CR))
    normalized = Replace(normalized, vbCr, Chr$(CR))
    Do While Right$(normalized, 1) = Chr$(CR)
        normalized = Left$(normalized, Len(normalized) - 1)
    Loop

    ' --- Resolve the destination address (numeric IPv4 only) ---
    Dim addr As SOCKADDR_IN
    Dim ipLong As Long
    ipLong = wsa_inet_addr(hostText)
    If ipLong = SOCKET_ERROR Then
        Err.Raise vbObjectError + 2, , "'" & hostText & "' is not a dotted IPv4 address (e.g. 127.0.0.1). " & _
            "Resolve a hostname to an IP first (e.g. nslookup) and enter the IP in B4."
    End If

    ' --- Winsock startup ---
    Dim wsaData As WSADATA
    If WSAStartup(&H202, wsaData) <> 0 Then
        Err.Raise vbObjectError + 3, , "WSAStartup failed."
    End If
    wsaStarted = True

    s = wsa_socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
    If s = INVALID_SOCKET Then
        Err.Raise vbObjectError + 4, , "socket() failed (WSAGetLastError=" & WSAGetLastError() & ")."
    End If

    Dim rcvTimeout As Long, sndTimeout As Long
    rcvTimeout = RECV_TIMEOUT_MS
    sndTimeout = SEND_TIMEOUT_MS
    Call wsa_setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, rcvTimeout, 4)
    Call wsa_setsockopt(s, SOL_SOCKET, SO_SNDTIMEO, sndTimeout, 4)

    addr.sin_family = AF_INET
    addr.sin_port = wsa_htons(CInt(portValue))
    addr.sin_addr = ipLong

    If wsa_connect(s, addr, LenB(addr)) = SOCKET_ERROR Then
        Dim connErr As Long
        connErr = WSAGetLastError()
        Err.Raise vbObjectError + 5, , "connect() to " & hostText & ":" & portValue & _
            " failed (WSAGetLastError=" & connErr & "). Is the IRIS production running and the ADT_TCP_Service enabled on this port?"
    End If

    ' --- Build the MLLP frame: VT + UTF-8(message) + FS + CR ---
    Dim bodyBytes() As Byte
    bodyBytes = StringToUtf8Bytes(normalized)

    Dim frame() As Byte
    Dim bodyLen As Long, frameLen As Long
    bodyLen = UBound(bodyBytes) - LBound(bodyBytes) + 1
    frameLen = bodyLen + 3
    ReDim frame(0 To frameLen - 1)
    frame(0) = VT
    Dim i As Long
    For i = 0 To bodyLen - 1
        frame(i + 1) = bodyBytes(i)
    Next i
    frame(frameLen - 2) = FS
    frame(frameLen - 1) = CR

    Dim sent As Long
    sent = wsa_send(s, frame(0), frameLen, 0)
    If sent = SOCKET_ERROR Then
        Err.Raise vbObjectError + 6, , "send() failed (WSAGetLastError=" & WSAGetLastError() & ")."
    ElseIf sent <> frameLen Then
        Err.Raise vbObjectError + 7, , "send() only wrote " & sent & " of " & frameLen & " bytes."
    End If

    ' --- Read the MLLP ACK frame: wait for VT ... FS CR, or report why we didn't get one ---
    Dim ackBytes() As Byte
    Dim ackLen As Long
    ReDim ackBytes(0 To 65535)
    ackLen = 0

    Dim recvBuf(0 To 4095) As Byte
    Dim n As Long
    Dim sawFS As Boolean
    sawFS = False

    Do
        n = wsa_recv(s, recvBuf(0), 4096, 0)
        If n > 0 Then
            Dim j As Long
            For j = 0 To n - 1
                If ackLen > UBound(ackBytes) Then
                    ReDim Preserve ackBytes(0 To UBound(ackBytes) * 2)
                End If
                ackBytes(ackLen) = recvBuf(j)
                ackLen = ackLen + 1
                If sawFS And recvBuf(j) = CR Then
                    GoTo GotFullAck
                End If
                sawFS = (recvBuf(j) = FS)
            Next j
        ElseIf n = 0 Then
            If ackLen = 0 Then
                Err.Raise vbObjectError + 8, , "Connection closed by the remote host before any ACK bytes were received. " & _
                    "IRIS's ADT_TCP_Service uses StayConnected=0, so this can happen if the message itself was rejected at the transport/parse level before an ACK could be built."
            Else
                Err.Raise vbObjectError + 9, , "Connection closed by the remote host mid-ACK (" & ackLen & " bytes received, no terminating FS+CR seen)."
            End If
        Else
            Dim recvErr As Long
            recvErr = WSAGetLastError()
            If recvErr = 10054 Then
                Err.Raise vbObjectError + 10, , "recv() failed: connection was forcibly closed by the remote host (WSAECONNRESET/10054). " & _
                    "Usually means IRIS tore down the socket before/while responding - check the HL7 message framing (CR segment separators, valid MSH-9/MSH-10) and the IRIS Event Log."
            ElseIf recvErr = 10060 Then
                Err.Raise vbObjectError + 11, , "recv() timed out after " & (RECV_TIMEOUT_MS \ 1000) & "s waiting for an ACK (WSAETIMEDOUT/10060). " & _
                    "Check the production is running, ADT_TCP_Service is enabled, and the host/port are correct."
            Else
                Err.Raise vbObjectError + 12, , "recv() failed (WSAGetLastError=" & recvErr & ")."
            End If
        End If
    Loop

GotFullAck:
    Call wsa_closesocket(s)
    s = INVALID_SOCKET
    Call WSACleanup
    wsaStarted = False

    ' Strip the VT/FS/CR framing and decode as UTF-8 for display.
    Dim ackTrimmed() As Byte
    Dim start As Long, finish As Long
    start = 0
    If ackLen > 0 And ackBytes(0) = VT Then start = 1
    finish = ackLen - 1
    If finish >= start And ackBytes(finish) = CR Then finish = finish - 1
    If finish >= start And ackBytes(finish) = FS Then finish = finish - 1

    Dim ackText As String
    If finish >= start Then
        Dim trimmedLen As Long
        trimmedLen = finish - start + 1
        ReDim ackTrimmed(0 To trimmedLen - 1)
        For i = 0 To trimmedLen - 1
            ackTrimmed(i) = ackBytes(start + i)
        Next i
        ackText = Utf8BytesToString(ackTrimmed)
    Else
        ackText = "(empty ACK body)"
    End If

    ws.Range("A23").Value = "ACK received " & Format$(Now, "yyyy-mm-dd hh:nn:ss") & ":" & vbLf & ackText
    Exit Sub

ErrHandler:
    Dim msg As String
    msg = "ERROR: " & Err.Description
    ws.Range("A23").Value = msg
    If s <> INVALID_SOCKET Then
        Call wsa_closesocket(s)
    End If
    If wsaStarted Then
        Call WSACleanup
    End If
End Sub

' ---------- UTF-8 helpers (VBA has no native UTF-8 codec; ADODB.Stream provides one) ----------

Private Function StringToUtf8Bytes(ByVal s As String) As Byte()
    Dim stm As Object
    Set stm = CreateObject("ADODB.Stream")
    stm.Type = 2 ' adTypeText
    stm.Charset = "utf-8"
    stm.Open
    stm.WriteText s
    stm.Position = 0
    stm.Type = 1 ' adTypeBinary
    Dim raw() As Byte
    raw = stm.Read
    stm.Close

    ' ADODB's utf-8 writer prepends a 3-byte BOM (EF BB BF); strip it.
    If (UBound(raw) - LBound(raw) + 1) >= 3 Then
        If raw(0) = &HEF And raw(1) = &HBB And raw(2) = &HBF Then
            Dim n As Long, k As Long
            n = (UBound(raw) - LBound(raw) + 1) - 3
            Dim trimmed() As Byte
            If n > 0 Then
                ReDim trimmed(0 To n - 1)
                For k = 0 To n - 1
                    trimmed(k) = raw(k + 3)
                Next k
            Else
                ReDim trimmed(0 To 0)
            End If
            StringToUtf8Bytes = trimmed
            Exit Function
        End If
    End If
    StringToUtf8Bytes = raw
End Function

Private Function Utf8BytesToString(ByRef bytes() As Byte) As String
    Dim stm As Object
    Set stm = CreateObject("ADODB.Stream")
    stm.Type = 1 ' adTypeBinary
    stm.Open
    stm.Write bytes
    stm.Position = 0
    stm.Type = 2 ' adTypeText
    stm.Charset = "utf-8"
    Utf8BytesToString = stm.ReadText
    stm.Close
End Function
