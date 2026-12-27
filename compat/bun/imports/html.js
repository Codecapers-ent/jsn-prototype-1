// Behaviour: importing an .html file as a Bun.serve route
//
// The import is a page that Bun.serve sends for its route.
//

import page from "./data/page.html"

const server = Bun.serve({ port: 0, hostname: "127.0.0.1", development: false, routes: { "/": page } })
const response = await fetch(server.url)
const text = await response.text()
console.log(response.status, response.headers.get("content-type"), text.includes("<h1>A page</h1>"))
await server.stop(true)
