// Long program for scripts/perf-gc-flat-heap.sh: each round makes objects, arrays, closures,
// strings, Maps, Sets, classes and symbols that nothing keeps once the round ends, so the heap
// must stay the same size however many rounds run. The rounds come from the first argument.
const rounds = Number(process.argv.at(-1)) || 20;
class Point {
  #secret;
  constructor(x, y) { this.x = x; this.y = y; this.#secret = { x, y }; }
  get secret() { return this.#secret; }
}
let checksum = 0;
for (let round = 0; round < rounds; round += 1) {
  const items = [];
  for (let i = 0; i < 2000; i += 1) {
    const point = new Point(i, round);
    const closure = () => point.x + i;
    const record = { point, closure, name: `item-${round}-${i}`, list: [i, i + 1, { nested: [i] }] };
    items.push(record);
  }
  const map = new Map(items.map((item, index) => [item.name, item]));
  const set = new Set(items.map((item) => item.point));
  const symbols = items.slice(0, 100).map((item) => Symbol(item.name));
  let text = "";
  for (const item of items) text += item.name.slice(0, 3);
  checksum += map.size + set.size + symbols.length + text.length + items[1999].closure() + items[0].point.secret.y;
}
console.log("done", checksum > 0);
