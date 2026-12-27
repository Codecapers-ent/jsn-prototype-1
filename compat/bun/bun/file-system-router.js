// Behaviour: Bun.FileSystemRouter, matching Next.js style routes
//
// Builds a pages folder and matches static, dynamic and catch-all routes.
//

import { mkdtempSync, rmSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"

const folder = mkdtempSync(join(tmpdir(), "jsn-compat-"))
for (const name of ["index.tsx", "about.tsx", "blog/[slug].tsx", "docs/[...rest].tsx"]) {
  await Bun.write(join(folder, name), "")
}
const router = new Bun.FileSystemRouter({
  dir: folder, style: "nextjs", origin: "https://example.com", assetPrefix: "_next/",
})
console.log(Object.keys(router.routes).sort().join())
for (const path of ["/", "/about?x=1", "/blog/hello", "/docs/a/b", "/none"]) {
  const match = router.match(path)
  console.log(path, match && JSON.stringify([match.name, match.kind, match.pathname, match.params,
    match.query, match.src]))
}
rmSync(folder, { recursive: true })
