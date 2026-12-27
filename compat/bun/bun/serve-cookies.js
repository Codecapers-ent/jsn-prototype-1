// Behaviour: the cookies of a Bun.serve request
//
// Reads, sets and deletes cookies on request.cookies, which Bun writes to the response.
//

const server = Bun.serve({
  port: 0,
  hostname: "127.0.0.1",
  routes: {
    "/": request => {
      const seen = request.cookies.get("seen")
      request.cookies.set("next", "2", { httpOnly: true, path: "/" })
      request.cookies.delete("seen")
      return new Response(seen)
    },
  },
})
const response = await fetch(server.url, { headers: { cookie: "seen=1; other=x" } })
console.log(await response.text())
for (const cookie of response.headers.getSetCookie()) {
  console.log(cookie)
}
await server.stop(true)
