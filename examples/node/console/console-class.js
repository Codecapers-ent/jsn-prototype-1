//
// The Console class from node:console: a console of your own writing to the streams it
// is given, with its own counts, groups and inspect options.
//

import { Console } from "node:console"
import { EventEmitter } from "node:events"

class Sink extends EventEmitter {
  constructor() {
    super()
    this.chunks = []
  }

  write(text) {
    this.chunks.push(text)
    return true
  }
}

const out = new Sink()
const err = new Sink()
const mine = new Console({ stdout: out, stderr: err })
mine.log("hello %s", "world")
mine.group("group")
mine.log("indented")
mine.groupEnd()
mine.count("calls")
mine.count("calls")
mine.warn("careful")
mine.assert(false, "not so")
mine.dir({ a: { b: 1 } }, { depth: 0 })
console.log(JSON.stringify(out.chunks))
console.log(JSON.stringify(err.chunks))
console.log(mine instanceof Console, Object.getPrototypeOf(mine) === Console.prototype)
const detached = mine.log
detached("detached still writes")
console.log(JSON.stringify(out.chunks[out.chunks.length - 1]))
const wide = new Console({ stdout: out, groupIndentation: 4, inspectOptions: { depth: 0 } })
wide.group()
wide.log({ a: { b: 1 } })
wide.groupEnd()
console.log(JSON.stringify(out.chunks[out.chunks.length - 1]))
const twoStreams = Console(out, err)
twoStreams.log("made without new")
console.log(JSON.stringify(out.chunks[out.chunks.length - 1]))
for (const make of [
  () => new Console(),
  () => new Console({ stdout: {} }),
  () => new Console({ stdout: out, colorMode: "sometimes" }),
  () => new Console({ stdout: out, groupIndentation: -1 }),
]) {
  try {
    make()
    console.log("no error")
  } catch (error) {
    console.log(error.code, error.message)
  }
}
