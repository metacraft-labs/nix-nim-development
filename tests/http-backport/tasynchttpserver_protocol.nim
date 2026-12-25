# Is a protocol without a minor version ("HTTP/", "HTTP/1") answered like any
# other request, instead of ending the server process with an IndexDefect?
#
# Written for this package: the upstream commit has no test of its own.

import std/[asynchttpserver, asyncdispatch, asyncnet, assertions, strutils]

proc statusFor(protocol: string): Future[string] {.async.} =
  let server = newAsyncHttpServer()
  server.listen(Port(0), address = "127.0.0.1")
  proc handler(request: Request) {.async, gcsafe.} =
    await request.respond(Http200, "ok")
  let client = newAsyncSocket()
  let accepted = server.acceptRequest(handler)
  await client.connect("127.0.0.1", server.getPort())
  await accepted
  await client.send("GET / " & protocol & "\r\nHost: x\r\n\r\n")
  let line = client.recvLine()
  doAssert await line.withTimeout(2000)
  result = await line
  client.close()
  server.close()

for protocol in ["HTTP/1.1", "HTTP/1", "HTTP/"]:
  let status = waitFor statusFor(protocol)
  doAssert status.startsWith("HTTP/1.1 "), protocol & ": " & status
