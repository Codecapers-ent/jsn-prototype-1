// Long program for scripts/perf-gc-flat-heap.sh: each round puts fresh keys in a WeakMap and a
// WeakSet, WeakRefs to fresh objects and targets in a FinalizationRegistry, and drops them all, so
// the weak containers must let them go and the heap stay the same size however many rounds run. The
// registry's callbacks run as jobs, so each round ends with a turn of the job queue.
const rounds = Number(process.argv.at(-1)) || 20;
const map = new WeakMap();
const set = new WeakSet();
const registry = new FinalizationRegistry(() => {});
const refs = [];
let checksum = 0;
async function run() {
  for (let round = 0; round < rounds; round += 1) {
    for (let i = 0; i < 2000; i += 1) {
      const key = { round, i, payload: new Array(8).fill(i) };
      map.set(key, { value: [key.payload] });
      set.add(key);
      registry.register(key, i);
      if (i % 100 === 0) refs.push(new WeakRef(key));
      checksum += map.get(key).value[0].length;
    }
    if (refs.length > 100) refs.splice(0, refs.length - 100);
    await null;
  }
  console.log("done", checksum > 0);
}
run();
