//
// Builds the application: middleware that numbers and logs each request, turns errors into
// responses and stops requests that run too long, and the routes of a small users API. A bug in
// a handler becomes a 500 response that names only the kind of error, so its details stay on the
// server.
//

import { Router, HttpError } from "./router.js"
import { UserStore } from "./database.js"

//
// Resolves after the delay in milliseconds.
//
function sleep(milliseconds) {
  return new Promise((resolve) => {
    setTimeout(resolve, milliseconds)
  })
}

//
// Returns the router of the application, with its own store, and the log its middleware writes.
//
export function createApp({ timeoutMilliseconds }) {
  const store = new UserStore()
  const log = []
  let requestCount = 0
  const router = new Router()

  router.use(async (context, next) => {
    requestCount += 1
    const number = requestCount
    log.push(`#${number} start ${context.request.method} ${context.request.path}`)
    await next()
    log.push(`#${number} end ${context.response.status}`)
  })

  router.use(async (context, next) => {
    try {
      await next()
    } catch (error) {
      if (error instanceof HttpError) {
        context.response.status = error.status
        context.response.body = {
          error: error.message,
        }
      } else {
        context.response.status = 500
        context.response.body = {
          error: `internal error: ${error.name}`,
        }
      }
    }
  })

  router.use(async (context, next) => {
    let timer
    const timeout = new Promise((resolve, reject) => {
      timer = setTimeout(() => {
        reject(new HttpError(504, `timed out after ${timeoutMilliseconds} ms`))
      }, timeoutMilliseconds)
    })
    try {
      await Promise.race([next(), timeout])
    } finally {
      clearTimeout(timer)
    }
  })

  router.get("/users", async () => {
    const users = await store.list()
    return users.map((user) => user.name)
  })

  router.get("/users/:id", async ({ params }) => {
    const user = await store.find(Number(params.id))
    if (user === undefined) {
      throw new HttpError(404, `no user ${params.id}`)
    }
    return user
  })

  router.post("/users", async ({ request, response }) => {
    const name = request.body?.name?.trim()
    if (!name) {
      throw new HttpError(400, "a user needs a name")
    }
    response.status = 201
    return store.create(name)
  })

  router.delete("/users/:id", async ({ params, response }) => {
    if (!(await store.remove(Number(params.id)))) {
      throw new HttpError(404, `no user ${params.id}`)
    }
    response.status = 204
    return undefined
  })

  router.get("/slow/:milliseconds", async ({ params }) => {
    await sleep(Number(params.milliseconds))
    return `waited ${params.milliseconds} ms`
  })

  router.get("/crash", async () => {
    await sleep(1)
    null.property
  })

  router.get("/files/:folder/:name.txt", async ({ params }) => {
    return `file ${params.name}.txt in ${params.folder}`
  })

  return {
    router,
    log,
  }
}
