// node:trace_events: Tracing objects from createTracing, turned on and off, their inspect
// form, the sorted list getEnabledCategories gives, and the errors for wrong options. node
// writes its trace file into the current directory, so the example moves to a directory of
// its own under the temporary directory first.

import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import traceEvents from "node:trace_events";
import util from "node:util";

process.chdir(fs.mkdtempSync(path.join(os.tmpdir(), "trace-events-")));

const { createTracing, getEnabledCategories } = traceEvents;
console.log(getEnabledCategories());
const perf = createTracing({ categories: ["node.perf", "v8"] });
const hooks = createTracing({ categories: ["node.perf", "node.async_hooks"] });
console.log(perf.enabled, perf.categories, util.inspect(perf));
perf.enable();
hooks.enable();
console.log(perf.enabled, getEnabledCategories(), util.inspect([perf]));
perf.disable();
console.log(getEnabledCategories());
hooks.disable();
console.log(getEnabledCategories());

const attempts = [
  () => createTracing(),
  () => createTracing({}),
  () => createTracing({ categories: [] }),
  () => createTracing({ categories: [1] }),
];
for (const attempt of attempts) {
  try {
    attempt();
  } catch (error) {
    console.log(error.name, error.code, error.message);
  }
}

