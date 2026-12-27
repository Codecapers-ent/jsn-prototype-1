// Behaviour: Bun.serve, with routes, parameters, methods and errors
//
// Serves on a free loopback port and prints what fetch gets back from each route.
//

const server = Bun.serve({
  port: 0,
  hostname: "127.0.0.1",
  routes: {
    "/static": new Response("static"),
    "/users/:id": request => Response.json({ id: request.params.id }),
    "/method": {
      GET: () => new Response("got"),
      POST: async request => new Response(await request.text()),
    },
    "/files/*": request => new Response(new URL(request.url).pathname),
    "/throws": () => { throw new Error("broken") },
  },
  fetch: () => new Response("not found", { status: 404 }),
  error: error => new Response(error.message, { status: 500 }),
})
const get = async (path, init) => {
  const response = await fetch(new URL(path, server.url), init)
  console.log(path, response.status, response.headers.get("content-type"), await response.text())
}
await get("/static")
await get("/users/42")
await get("/method")
await get("/method", { method: "POST", body: "posted" })
await get("/files/a/b")
await get("/throws")
await get("/none")
console.log(server.port > 0, server.hostname, server.protocol)
await server.stop(true)
