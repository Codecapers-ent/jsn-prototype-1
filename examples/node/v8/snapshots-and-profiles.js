// node:v8's startupSnapshot, heap snapshots, coverage and the CPU and heap profilers. A
// program that is not building a startup snapshot can only ask whether it is, a heap
// snapshot is V8's .heapsnapshot JSON, whose shape the example checks, and the profiles'
// figures differ from engine to engine, so the example prints their keys and the errors.
import fs from "node:fs";
import v8 from "node:v8";

const { startupSnapshot } = v8;
console.log(Object.keys(startupSnapshot), startupSnapshot.isBuildingSnapshot());
for (const name of ["addSerializeCallback", "addDeserializeCallback", "setDeserializeMainFunction"]) {
  try {
    startupSnapshot[name](() => {});
  } catch (error) {
    console.log(error.name, error.code, error.message);
  }
}

const check = (text) => {
  const snapshot = JSON.parse(text);
  const { meta, node_count, edge_count } = snapshot.snapshot;
  const nodeFields = meta.node_fields.length;
  const edgeFields = meta.edge_fields.length;
  let edges = 0;
  for (let index = 0; index < snapshot.nodes.length; index += nodeFields) {
    edges += snapshot.nodes[index + 4];
  }
  return [
    Object.keys(snapshot).join(),
    meta.node_fields.join(),
    meta.edge_fields.join(),
    meta.node_types[0].length,
    snapshot.nodes.length === node_count * nodeFields,
    snapshot.edges.length === edge_count * edgeFields,
    edges === edge_count,
    snapshot.edges.every((value, index) => index % edgeFields !== 2 || value % nodeFields === 0),
    snapshot.strings.includes("(GC roots)"),
    snapshot.strings[0],
  ];
};

const file = v8.writeHeapSnapshot("example.heapsnapshot");
console.log(file, check(fs.readFileSync(file, "utf8")));
fs.unlinkSync(file);
const named = v8.writeHeapSnapshot();
console.log(/^Heap\.\d{8}\.\d{6}\.\d+\.0\.001\.heapsnapshot$/.test(named));
fs.unlinkSync(named);
for (const bad of [1, "a\0b"]) {
  try {
    v8.writeHeapSnapshot(bad);
  } catch (error) {
    console.log(error.name, error.code);
  }
}
try {
  v8.getHeapSnapshot({ exposeInternals: 1 });
} catch (error) {
  console.log(error.name, error.code, error.message);
}
const stream = v8.getHeapSnapshot();
console.log(stream.constructor.name, stream instanceof (await import("node:stream")).Readable);
const chunks = [];
stream.on("data", (chunk) => chunks.push(chunk));
stream.on("end", () => {
  console.log("stream", check(Buffer.concat(chunks).toString("utf8")));

  console.log(v8.takeCoverage(), v8.stopCoverage());
  for (const limit of [0, 1.5, "1"]) {
    try {
      v8.setHeapSnapshotNearHeapLimit(limit);
    } catch (error) {
      console.log(error.name, error.code, error.message);
    }
  }
  console.log(v8.setHeapSnapshotNearHeapLimit(1), v8.setHeapProfileNearHeapLimit(2), v8.setHeapProfileNearHeapLimit(3));

  const cpu = v8.startCpuProfile({ sampleInterval: 1 });
  const profile = JSON.parse(cpu.stop());
  console.log(Object.keys(profile), Object.keys(profile.nodes[0]), profile.nodes[0].callFrame.functionName, cpu.stop());
  for (const options of [{ sampleInterval: -1 }, { maxBufferSize: 0 }, 1]) {
    try {
      v8.startCpuProfile(options);
    } catch (error) {
      console.log(error.name, error.code, error.message);
    }
  }
  const heap = v8.startHeapProfile();
  try {
    v8.startHeapProfile();
  } catch (error) {
    console.log(error.name, error.code, error.message);
  }
  const heapProfile = JSON.parse(heap.stop());
  console.log(Object.keys(heapProfile), Object.keys(heapProfile.head), heap.stop());
  for (const options of [{ sampleInterval: 0 }, { stackDepth: -1 }, { forceGC: 1 }]) {
    try {
      v8.startHeapProfile(options);
    } catch (error) {
      console.log(error.name, error.code, error.message);
    }
  }
  {
    using disposed = v8.startCpuProfile();
  }
  console.log("disposed");
});
