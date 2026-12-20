// Behaviour: v8.startupSnapshot, v8.getHeapSnapshot and the profilers
//
// Refuses snapshot callbacks outside a snapshot build, streams a heap snapshot of V8's
// shape, and starts and stops a CPU and a heap profile.
//

import v8 from "node:v8"

try { v8.startupSnapshot.addSerializeCallback(() => {}) } catch (error) { console.log(error.code, v8.startupSnapshot.isBuildingSnapshot()) }
const chunks = []
v8.getHeapSnapshot().on("data", (chunk) => chunks.push(chunk)).on("end", () => {
  const snapshot = JSON.parse(Buffer.concat(chunks).toString())
  console.log(Object.keys(snapshot), snapshot.nodes.length === snapshot.snapshot.node_count * 6)
  console.log(Object.keys(JSON.parse(v8.startCpuProfile().stop())), Object.keys(JSON.parse(v8.startHeapProfile().stop())))
})
