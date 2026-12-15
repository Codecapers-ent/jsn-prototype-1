// Behaviour: an HTTP server and client
//
// Starts a server on a free local port, fetches from it, and closes it.
//

import http from "node:http"

const server = http.createServer((request, response) => {
  response.setHeader("content-type", "text/plain")
  response.end(`${request.method} ${request.url}`)
})
await new Promise(resolve => server.listen(0, "127.0.0.1", resolve))
const { port } = server.address()
const response = await fetch(`http://127.0.0.1:${port}/path?q=1`)
console.log(response.status, response.headers.get("content-type"), await response.text())
http.get(`http://127.0.0.1:${port}/again`, reply => {
  let body = ""
  reply.on("data", chunk => body += chunk)
  reply.on("end", () => {
    console.log(reply.statusCode, body)
    server.close(() => console.log("closed"))
  })
})
