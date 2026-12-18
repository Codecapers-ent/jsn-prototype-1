// Behaviour: test run
//
// run with no files gives a TestsStream reporting an empty run.

import { run } from "node:test"

const stream = run({ files: [] })
console.log(stream.constructor.name)
const types = []
for await (const event of stream) {
    types.push(event.type)
    if (event.type === "test:summary") {
        console.log(event.data.success, event.data.counts.tests)
    }
}
console.log(types.length, types[0], types[types.length - 1])
