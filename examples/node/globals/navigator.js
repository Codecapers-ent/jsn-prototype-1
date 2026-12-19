// The navigator global and navigator.locks, the Web Locks API: the Navigator getters, an
// exclusive lock that queues the next request, shared locks held together, an ifAvailable
// request that misses, a stolen lock, a request an AbortSignal cancels, query, and the
// errors for wrong arguments.

function describe(error) {
  return `${error.name} ${error.code}`;
}

console.log(typeof navigator, navigator instanceof Navigator, Object.keys(Navigator.prototype));
console.log(navigator.userAgent, navigator.languages[0] === navigator.language, Object.isFrozen(navigator.languages));
console.log(typeof navigator.platform, Number.isInteger(navigator.hardwareConcurrency), navigator.hardwareConcurrency > 0);
console.log(navigator.locks === navigator.locks, Object.prototype.toString.call(navigator.locks));
try {
  new Navigator();
} catch (error) {
  console.log(describe(error));
}

const { locks } = navigator;
const order = [];
const first = locks.request("file", async (lock) => {
  order.push(`first holds ${lock.name} ${lock.mode} ${Object.prototype.toString.call(lock)}`);
  await new Promise((resolve) => setTimeout(resolve, 5));
  order.push("first lets go");
  return "first result";
});
const second = locks.request("file", (lock) => {
  order.push(`second holds ${lock.name}`);
  return "second result";
});
const missed = locks.request("file", { ifAvailable: true }, (lock) => {
  order.push(`ifAvailable got ${lock}`);
  return "missed";
});
const readers = [1, 2].map((reader) =>
  locks.request("table", { mode: "shared" }, async (lock) => {
    order.push(`reader ${reader} holds ${lock.mode}`);
    await null;
    return reader;
  }),
);

const state = await locks.query();
console.log(state.pending.map((info) => `${info.name} ${info.mode} ${typeof info.clientId}`));
console.log(await first, await second, await missed, await Promise.all(readers));
console.log(order);

const holder = locks.request("cache", () => new Promise(() => {}));
const stolen = holder.catch((error) => describe(error));
console.log(await locks.request("cache", { steal: true }, (lock) => `stole ${lock.name}`), await stolen);

const blocker = locks.request("queue", () => new Promise((resolve) => setTimeout(resolve, 5)));
const controller = new AbortController();
const cancelled = locks.request("queue", { signal: controller.signal }, () => "never runs");
controller.abort();
console.log(await cancelled.catch((error) => describe(error)));
await blocker;

const attempts = [
  () => locks.request("name"),
  () => locks.request("-name", () => {}),
  () => locks.request("name", { mode: "other" }, () => {}),
  () => locks.request("name", { steal: true, ifAvailable: true }, () => {}),
  () => locks.request("name", { signal: AbortSignal.abort() }, () => {}),
];
for (const attempt of attempts) {
  console.log(await attempt().catch((error) => describe(error)));
}
