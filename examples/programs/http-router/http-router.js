//
// Sends simulated HTTP requests through a promise-based router: first one at a time, then many at
// once, where each response arrives when its handler's timers are done. The responses of the
// requests sent at once print in the order they finish, which the timer delays decide.
//

import { createApp } from "./lib/app.js"

//
// Formats a response as one line: status and body as JSON.
//
function formatResponse(response) {
  let body = ""
  if (response.body !== undefined) {
    body = ` ${JSON.stringify(response.body)}`
  }
  return `${response.status}${body}`
}

//
// Sends the request through the router and prints the request and its response.
//
async function send(router, method, path, body) {
  const response = await router.handle({
    method,
    path,
    body,
  })
  console.log(`${method} ${path} -> ${formatResponse(response)}`)
  return response
}

//
// Runs the requests one at a time and then a batch at once.
//
async function main() {
  const { router, log } = createApp({
    timeoutMilliseconds: 3000,
  })

  console.log("One at a time:")
  await send(router, "POST", "/users", {
    name: "  Ada  ",
  })
  await send(router, "POST", "/users", {
    name: "Grace",
  })
  await send(router, "POST", "/users", {
    name: "   ",
  })
  await send(router, "GET", "/users")
  await send(router, "GET", "/users/2")
  await send(router, "GET", "/users/9")
  await send(router, "DELETE", "/users/1")
  await send(router, "DELETE", "/users/1")
  await send(router, "PUT", "/users/2")
  await send(router, "GET", "/nowhere")
  await send(router, "GET", "/crash")
  await send(router, "GET", "/files/docs/readme.txt")

  console.log("")
  console.log("At once, printed as each finishes:")
  const batch = [
    ["GET", "/slow/4000"],
    ["GET", "/users/2"],
    ["POST", "/users"],
    ["GET", "/slow/2000"],
    ["GET", "/missing"],
    ["GET", "/slow/5000"],
    ["GET", "/users"],
  ]
  const responses = await Promise.all(
    batch.map(([method, path]) => {
      return send(router, method, path, {
        name: "Edsger",
      })
    }),
  )
  const statuses = responses.map((response) => response.status)
  console.log(`statuses in the order sent: ${statuses.join(" ")}`)

  console.log("")
  console.log("Log of the middleware:")
  for (const line of log) {
    console.log(`  ${line}`)
  }
}

main()
