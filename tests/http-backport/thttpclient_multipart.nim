discard """
  matrix: "--mm:arc; --mm:refc"
  joinable: false
"""

# The headers of a multipart body are sent with that body only.

import std/[asynchttpserver, httpclient, asyncdispatch, assertions, net, strutils]

block: # bug #17810
  # the headers of a multipart body must not be sent with the next requests
  type Seen = ref object
    requests: seq[tuple[contentType, contentLength, body: string]]

  proc runServer(server: AsyncHttpServer; seen: Seen) {.async.} =
    proc cb(req: Request) {.async, gcsafe.} =
      seen.requests.add (
        req.headers.getOrDefault("Content-Type").toString,
        req.headers.getOrDefault("Content-Length").toString, req.body)
      if req.url.path == "/redirect":
        await req.respond(Http302, "", newHttpHeaders({"Location": "/"}))
      else:
        await req.respond(Http200, "OK")

    await server.acceptRequest(cb)

  proc runClient(url: string; seen: Seen; headers: HttpHeaders) {.async.} =
    let before = $headers
    let contentType = headers.getOrDefault("Content-Type").toString
    let c = newAsyncHttpClient(headers = headers)
    let data = newMultipartData({"output": "soap12"})

    discard await c.postContent(url, multipart = data)
    doAssert $c.headers == before
    discard await c.postContent(url, body = "testing")
    # the redirect is followed with a GET request that has no body
    discard await c.postContent(url & "/redirect", multipart = data)
    doAssert $c.headers == before
    discard await c.getContent(url)
    c.close()

    doAssert seen.requests.len == 5
    for i in [0, 2]:
      doAssert seen.requests[i].contentType.startsWith("multipart/form-data; boundary=")
      doAssert seen.requests[i].contentLength == $seen.requests[i].body.len
      doAssert "soap12" in seen.requests[i].body
    doAssert seen.requests[1] == (contentType, "7", "testing")
    for i in [3, 4]:
      doAssert seen.requests[i] == (contentType, "", "")

  for headers in [newHttpHeaders(),
                  newHttpHeaders({"Content-Type": "text/plain"}),
                  newHttpHeaders({"Content-Type": "text/plain"}, titleCase = true)]:
    let server = newAsyncHttpServer()
    server.listen(Port(0))
    let seen = Seen()
    asyncCheck runServer(server, seen)
    waitFor runClient("http://127.0.0.1:" & $server.getPort(), seen, headers)
    server.close()
