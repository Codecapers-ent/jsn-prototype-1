// Behaviour: bun:jsc, serialize, deserialize and the heap's figures
//
// Copies values through the structured clone format, and sets the time zone.
//

import { deserialize, estimateShallowMemoryUsageOf, heapSize, heapStats, serialize, setTimeZone }
  from "bun:jsc"

const copy = deserialize(serialize({ a: [1, "two"], b: new Map([[1, new Date(0)]]), c: 3n }))
console.log(JSON.stringify(copy.a), copy.b.get(1).getTime(), copy.c)
console.log(serialize("x", { binaryType: "nodebuffer" }) instanceof Buffer)
console.log(heapSize() > 0, heapStats().objectCount > 0, estimateShallowMemoryUsageOf({}) > 0)
console.log(setTimeZone("Asia/Tokyo"), new Date(0).getHours())
