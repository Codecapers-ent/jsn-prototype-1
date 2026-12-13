//
// Routes simulated HTTP requests to async handlers by method and path, with path parameters such
// as /users/:id and a chain of async middleware that each call next() to run the rest of the
// chain and can act on the response after it returns.
//

//
// An error a handler throws to answer with a status other than 500.
//
export class HttpError extends Error {
  //
  // Creates the error with the status code and the message.
  //
  constructor(status, message) {
    super(message)
    this.name = "HttpError"
    this.status = status
  }
}

//
// Compiles a path pattern such as /users/:id or /files/:name.txt into a RegExp with a named group
// per parameter. The other characters are escaped first, so a dot in the pattern matches only a
// dot.
//
function compilePattern(pattern) {
  const escaped = pattern.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")
  const source = escaped.replace(/:(\w+)/g, "(?<$1>[^/]+)")
  return new RegExp(`^${source}$`)
}

//
// The routes and the middleware of one application.
//
export class Router {
  //
  // Every route in the order it was added: method, pattern text, RegExp and handler.
  //
  #routes = []

  //
  // The middleware functions in the order they run.
  //
  #middleware = []

  //
  // Adds a middleware function, called as middleware(context, next).
  //
  use(middleware) {
    this.#middleware.push(middleware)
    return this
  }

  //
  // Adds a route for the method and the path pattern.
  //
  route(method, pattern, handler) {
    this.#routes.push({
      method,
      pattern,
      regexp: compilePattern(pattern),
      handler,
    })
    return this
  }

  //
  // Adds a GET route.
  //
  get(pattern, handler) {
    return this.route("GET", pattern, handler)
  }

  //
  // Adds a POST route.
  //
  post(pattern, handler) {
    return this.route("POST", pattern, handler)
  }

  //
  // Adds a DELETE route.
  //
  delete(pattern, handler) {
    return this.route("DELETE", pattern, handler)
  }

  //
  // Finds the handler for the request's method and path. Throws an HttpError of 404 when no
  // pattern matches the path and of 405 when patterns match but none for the method.
  //
  #match(method, path) {
    let pathMatched = false
    for (const route of this.#routes) {
      const match = route.regexp.exec(path)
      if (match === null) {
        continue
      }
      pathMatched = true
      if (route.method === method) {
        return {
          handler: route.handler,
          params: {
            ...match.groups,
          },
        }
      }
    }
    if (pathMatched) {
      throw new HttpError(405, `${method} is not allowed on ${path}`)
    }
    throw new HttpError(404, `nothing at ${path}`)
  }

  //
  // Runs the middleware chain and then the matched handler for the request, and resolves to the
  // response: an object of status and body.
  //
  async handle(request) {
    const context = {
      request,
      params: {},
      response: {
        status: 200,
        body: undefined,
      },
    }
    const chain = [
      ...this.#middleware,
      async (innerContext) => {
        const { handler, params } = this.#match(request.method, request.path)
        innerContext.params = params
        innerContext.response.body = await handler(innerContext)
      },
    ]

    //
    // Runs the chain from the index on. Each middleware gets a next that runs the rest.
    //
    const runFrom = async (index) => {
      const step = chain[index]
      await step(context, () => runFrom(index + 1))
    }

    await runFrom(0)
    return context.response
  }
}
