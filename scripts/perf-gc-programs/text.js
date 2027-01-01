// Long program for scripts/perf-gc-flat-heap.sh: each round parses and writes JSON, matches and
// replaces with regular expressions, makes errors with stacks and joins and splits strings, none
// of which anything keeps once the round ends, so the heap must stay the same size however many
// rounds run.
const rounds = Number(process.argv.at(-1)) || 20;
let checksum = 0;
for (let round = 0; round < rounds; round += 1) {
  const data = Array.from({ length: 500 }, (_, i) => ({ id: i, name: `name ${i}`, tags: ["a", "b", String(i)] }));
  const parsed = JSON.parse(JSON.stringify(data));
  const words = parsed.map((item) => item.name).join(" ").split(" ");
  const replaced = words.join(",").replace(/(\d+)/g, (match) => `<${match}>`);
  const matches = [...replaced.matchAll(/<(\d+)>/g)].length;
  const errors = [];
  for (let i = 0; i < 100; i += 1) {
    try {
      throw new RangeError(`bad ${i}`, { cause: { round } });
    } catch (error) {
      errors.push(error.stack.length);
    }
  }
  checksum += parsed.length + words.length + matches + errors.length + Number(BigInt(round) ** 3n % 7n);
}
console.log("done", checksum > 0);
