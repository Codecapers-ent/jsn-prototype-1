// node:v8's startupSnapshot and heap snapshots. A program that is not building a startup
// snapshot can only ask whether it is, and a heap snapshot is V8's .heapsnapshot JSON, whose
// shape the example checks.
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
});
