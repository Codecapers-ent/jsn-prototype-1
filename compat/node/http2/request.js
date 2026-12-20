// Behaviour: an HTTP/2 request and response over h2c
//
// A plain-text HTTP/2 server on a loopback port answers a POST with a body, and a client
// session reads the status, a header and the body.
//

import http2 from "node:http2"

const server = http2.createServer((req, res) => {
  let body = ""
  req.setEncoding("utf8")
  req.on("data", (chunk) => { body += chunk })
  req.on("end", () => {
    res.setHeader("content-type", "text/plain")
    res.end(`${req.method} ${req.url} ${body.length}`)
  })
})
server.listen(0, "127.0.0.1", () => {
  const client = http2.connect(`http://127.0.0.1:${server.address().port}`)
  const req = client.request({ ":method": "POST", ":path": "/echo" })
  req.on("response", (headers) => console.log(headers[":status"], headers["content-type"]))
  let data = ""
  req.setEncoding("utf8")
  req.on("data", (chunk) => { data += chunk })
  req.on("end", () => {
    console.log(data)
    client.close()
    server.close()
  })
  req.end("x".repeat(100000))
})
