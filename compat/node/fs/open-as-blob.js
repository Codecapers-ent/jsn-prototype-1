// Behaviour: fs.openAsBlob and fs.openAsBlobSync checking their arguments and reading a file
//
// Both check their options and path before they read, and openAsBlob throws those errors and
// a missing file's before it gives a promise.
//

import fs from "node:fs"
import os from "node:os"
import path from "node:path"

const directory = fs.mkdtempSync(path.join(os.tmpdir(), "jsn-blob-"))
const file = path.join(directory, "note.txt")
fs.writeFileSync(file, "blob text")
for (const name of ["openAsBlob", "openAsBlobSync"]) {
  for (const args of [[], [1], [path.join(directory, "missing.txt")], [file, 5], [file, null],
    [file, { type: 5 }]]) {
    try {
      const result = fs[name](...args)
      console.log(name, "returned", result instanceof Promise)
    } catch (error) {
      console.log(name, "threw", error.name, error.code, error.syscall)
    }
  }
}
const blob = await fs.openAsBlob(file, { type: "text/plain" })
console.log(blob.type, blob.size, await blob.text())
const sync = fs.openAsBlobSync(file)
console.log(JSON.stringify(sync.type), await sync.text())
fs.rmSync(directory, { recursive: true })
