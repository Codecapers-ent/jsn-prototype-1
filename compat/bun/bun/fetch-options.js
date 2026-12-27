// Behaviour: fetch's Bun options: a unix socket, a file URL and decompress
//
// Fetches over a unix socket, from a file, and a gzip response with and without decompressing it.
//

import { mkdtempSync, rmSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"

const folder = mkdtempSync(join(tmpdir(), "jsn-compat-"))
const unix = join(folder, "server.sock")
const server = Bun.serve({ unix, fetch: request => new Response(new URL(request.url).pathname) })
console.log(await (await fetch("http://localhost/over-unix", { unix })).text())
await server.stop(true)
await Bun.write(join(folder, "a.txt"), "from a file")
console.log(await (await fetch(Bun.pathToFileURL(join(folder, "a.txt")))).text())
const zipped = Bun.serve({
  port: 0,
  hostname: "127.0.0.1",
  fetch: () => new Response(Bun.gzipSync("zipped"), { headers: { "content-encoding": "gzip" } }),
})
console.log(await (await fetch(zipped.url)).text())
console.log((await (await fetch(zipped.url, { decompress: false })).bytes())[0])
await zipped.stop(true)
rmSync(folder, { recursive: true })
