# Does asynchttpserver hold a chunked request body to `maxBody`, and does
# httpclient refuse a response chunk size that does not fit in an int?
#
# Real sockets on an ephemeral loopback port. The server and the client share
# one process and one dispatcher, so the server's allocations show in
# getOccupiedMem. Every wait is bounded. One case runs per process
# (`chunked_body_bound <case>`), so a late error from a server without the
# bound cannot leak into another case. The case prints one line whose bytes do
# not depend on timing, and exits 1 when the body is not bounded or the
# response is misframed.
#
# Cases (maxBody = 4096):
#   chunked-within-limit   two chunks, 4096 bytes in total  -> 200, body intact
#   content-length-limit   Content-Length 4096 / 4097      -> 200 / 413
#   oversized-chunk        a single chunk declared at 256 MiB, no data sent
#                          -> 413 at once, no allocation of that size
#   endless-chunks         1 KiB chunks for as long as the server reads them,
#                          up to 256 KiB (64x the limit)  -> 413 near the limit
#   client-chunk-overflow  a response chunk size of 17 hex digits
#                          -> httpclient raises ProtocolError
#   negative-chunk         a chunk size of FFFFFFFFFFFFFFFF, which does not fit
#                          in an int -> 400, the handler never called (stock
#                          2.2.4 parses it as -1, and its read of -1 bytes
#                          fails instead)
import std/[asyncdispatch, asynchttpserver, asyncnet, httpclient, os, strutils]

const
  Limit = 4096
  OversizedChunk = 0x1000_0000          # 256 MiB, declared but never sent
  EndlessCap = 64 * Limit               # stop feeding after 256 KiB
  WaitMs = 2000

var failures = 0

proc report(name: string; ok: bool; detail: string) =
  echo name, ": ", (if ok: "PASS" else: "FAIL"), " ", detail
  if not ok: inc failures

type Session = object
  server: AsyncHttpServer
  client: AsyncSocket
  handled: ref bool
  body: ref string

proc open(): Future[Session] {.async.} =
  var s = Session(server: newAsyncHttpServer(maxBody = Limit),
                  client: newAsyncSocket(), handled: new bool, body: new string)
  let (handled, body) = (s.handled, s.body)
  proc handler(request: Request) {.async, gcsafe.} =
    handled[] = true
    body[] = request.body
    await request.respond(Http200, "ok")
  s.server.listen(Port(0), address = "127.0.0.1")
  let accepted = s.server.acceptRequest(handler)
  let connected = s.client.connect("127.0.0.1", s.server.getPort())
  doAssert await connected.withTimeout(WaitMs)
  await connected
  doAssert await accepted.withTimeout(WaitMs)
  await accepted
  result = s

proc close(s: Session) =
  s.client.close()
  s.server.close()

proc head(framing: string): string =
  "POST / HTTP/1.1\r\nHost: localhost\r\n" & framing & "\r\n\r\n"

# The status line, or "" if none arrived within the wait.
proc statusOf(fut: Future[string]): Future[string] {.async.} =
  if await fut.withTimeout(WaitMs): result = fut.read
  else: result = ""

proc exchange(request: string): Future[tuple[status, body: string; handled: bool]] {.async.} =
  let s = await open()
  await s.client.send(request)
  let status = await statusOf(s.client.recvLine())
  result = (status, s.body[], s.handled[])
  s.close()

proc chunkedWithinLimit() {.async.} =
  let half = repeat('a', Limit div 2)
  let r = await exchange(head("Transfer-Encoding: chunked") &
    toHex(half.len) & "\r\n" & half & "\r\n" &
    toHex(half.len) & "\r\n" & half & "\r\n0\r\n\r\n")
  report("chunked-within-limit", r.status.startsWith("HTTP/1.1 200") and
    r.handled and r.body == half & half, "status=" & r.status.strip)

proc contentLengthLimit() {.async.} =
  let at = await exchange(head("Content-Length: " & $Limit) & repeat('b', Limit))
  let over = await exchange(head("Content-Length: " & $(Limit + 1)))
  report("content-length-limit", at.status.startsWith("HTTP/1.1 200") and
    over.status.startsWith("HTTP/1.1 413") and not over.handled,
    "at=" & at.status.strip & " over=" & over.status.strip)

proc oversizedChunk() {.async.} =
  let s = await open()
  let before = getOccupiedMem()
  await s.client.send(head("Transfer-Encoding: chunked") &
                      toHex(OversizedChunk) & "\r\n")
  let status = await statusOf(s.client.recvLine())
  # The pending read (if any) still holds its buffer here.
  let grown = getOccupiedMem() - before
  s.close()
  report("oversized-chunk", status.startsWith("HTTP/1.1 413") and
    grown < OversizedChunk div 4,
    "status=" & (if status == "": "<none within " & $WaitMs & " ms>" else: status.strip) &
    " heap-growth=" & (if grown < OversizedChunk div 4: "<64MiB" else: ">=64MiB"))

proc negativeChunk() {.async.} =
  let s = await open()
  await s.client.send(head("Transfer-Encoding: chunked") & "FFFFFFFFFFFFFFFF\r\n")
  let status = await statusOf(s.client.recvLine())
  s.close()
  report("negative-chunk", status.startsWith("HTTP/1.1 400") and not s.handled[],
    "status=" & (if status == "": "<none within " & $WaitMs & " ms>" else: status.strip))

proc endlessChunks() {.async.} =
  let s = await open()
  let chunk = "400\r\n" & repeat('c', 1024) & "\r\n"
  await s.client.send(head("Transfer-Encoding: chunked"))
  let status = s.client.recvLine()
  var sent = 0
  while sent < EndlessCap and not status.finished:
    try:
      await s.client.send(chunk)
    except OSError:
      break                             # the server closed the connection
    sent += 1024
    discard await status.withTimeout(5)
  let line = await statusOf(status)
  s.close()
  report("endless-chunks", line.startsWith("HTTP/1.1 413") and
    sent <= 2 * Limit and not s.handled[],
    "status=" & (if line == "": "<none>" else: line.strip) &
    " fed=" & (if sent <= 2 * Limit: "<=8KiB" else: $(sent div 1024) & "KiB"))

proc clientChunkOverflow() {.async.} =
  let listener = newAsyncSocket()
  listener.bindAddr(Port(0), "127.0.0.1")
  listener.listen()
  proc serveOnce() {.async.} =
    let peer = await listener.accept()
    while (await peer.recvLine()) notin ["\r\n", ""]: discard
    await peer.send("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n" &
                    "10000000000000005\r\nhello\r\n0\r\n\r\n")
    peer.close()
  asyncCheck serveOnce()
  let client = newAsyncHttpClient()
  var outcome: string
  try:
    outcome = "body=" & await client.getContent("http://127.0.0.1:" &
      $listener.getLocalAddr()[1].uint16 & "/")
  except ProtocolError as e:
    outcome = "ProtocolError: " & e.msg.splitLines()[0]   # debug builds append a traceback
  client.close()
  listener.close()
  report("client-chunk-overflow", outcome.startsWith("ProtocolError"), outcome)

case (if paramCount() == 1: paramStr(1) else: "")
of "chunked-within-limit": waitFor chunkedWithinLimit()
of "content-length-limit": waitFor contentLengthLimit()
of "oversized-chunk": waitFor oversizedChunk()
of "endless-chunks": waitFor endlessChunks()
of "client-chunk-overflow": waitFor clientChunkOverflow()
of "negative-chunk":
  # A server that reads the -1 bytes fails its connection task, and that
  # failure surfaces here, out of the dispatcher: reported, not a crash.
  try: waitFor negativeChunk()
  except CatchableError, Defect:
    report("negative-chunk", false, "status=<server failed: " & $getCurrentException().name & ">")
else: quit("usage: chunked_body_bound <case>", 2)
quit(if failures == 0: 0 else: 1)
