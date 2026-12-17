//
// console.time, timeLog and timeEnd: a timer per label, writing the label and how long
// it ran. The durations differ from run to run, so the example prints the shape of
// each line instead of the line itself.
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
const mine = new Console({ stdout: out, stderr: out })
mine.time("work")
mine.timeLog("work", "halfway")
mine.timeEnd("work")
mine.time()
mine.timeEnd()
for (const chunk of out.chunks) {
  console.log(/^(work|default): [0-9.]+m?s( halfway)?\n$/.test(chunk), chunk.split(":")[0])
}
