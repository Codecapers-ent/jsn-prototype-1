// Behaviour: v8.GCProfiler
//
// Starts and stops a profiler, which gives the profile's keys, and undefined when stopped
// again.
//

import { GCProfiler } from "node:v8"

const profiler = new GCProfiler()
profiler.start()
const profile = profiler.stop()
console.log(Object.keys(profile), profile.version, Array.isArray(profile.statistics), profiler.stop())
