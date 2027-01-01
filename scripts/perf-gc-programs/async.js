// Long program for scripts/perf-gc-flat-heap.sh: each round runs async functions, promise
// chains, generators, async generators and timers whose values nothing keeps once the round
// ends, so the heap must stay the same size however many rounds run.
const rounds = Number(process.argv.at(-1)) || 20;
function* numbers(count) {
  for (let i = 0; i < count; i += 1) yield { i, label: `n${i}` };
}
async function* later(count) {
  for (let i = 0; i < count; i += 1) {
    await null;
    yield [i, String(i)];
  }
}
async function work(round) {
  let total = 0;
  for (const value of numbers(5000)) total += value.i;
  for await (const [i] of later(2000)) total += i;
  const settled = await Promise.allSettled(
    Array.from({ length: 2000 }, (_, i) => (i % 2 ? Promise.resolve({ i }) : Promise.reject(new Error(`r${round}`)))),
  );
  total += settled.filter((result) => result.status === "fulfilled").length;
  await new Promise((resolve) => setTimeout(resolve, 0));
  await new Promise((resolve) => setImmediate(() => queueMicrotask(resolve)));
  return total;
}
let checksum = 0;
for (let round = 0; round < rounds; round += 1) checksum += await work(round);
console.log("done", checksum > 0);
