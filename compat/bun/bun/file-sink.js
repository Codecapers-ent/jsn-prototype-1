// Behaviour: a file's writer, writing in parts
//
// Writes strings and bytes to a FileSink, flushes it and ends it.
//

import { mkdtempSync, rmSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"

const folder = mkdtempSync(join(tmpdir(), "jsn-compat-"))
const path = join(folder, "a.txt")
const sink = Bun.file(path).writer({ highWaterMark: 8 })
sink.write("one ")
sink.write(new TextEncoder().encode("two "))
await sink.flush()
sink.write("three")
await sink.end()
console.log(await Bun.file(path).text())
rmSync(folder, { recursive: true })
