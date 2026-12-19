// Behaviour: Web Locks through navigator.locks, queued, shared, missed and stolen
const { locks } = navigator;
const order = [];
const first = locks.request("item", async (lock) => {
  order.push(`first ${lock.name} ${lock.mode}`);
  await new Promise((resolve) => setTimeout(resolve, 5));
  return 1;
});
const second = locks.request("item", () => {
  order.push("second");
  return 2;
});
const missed = locks.request("item", { ifAvailable: true }, (lock) => {
  order.push(`missed ${lock}`);
  return 3;
});
const shared = [4, 5].map((value) =>
  locks.request("list", { mode: "shared" }, (lock) => {
    order.push(`shared ${lock.mode}`);
    return value;
  }),
);
const { pending } = await locks.query();
console.log(pending.length, await first, await second, await missed, await Promise.all(shared));
console.log(order.join(", "));
const held = locks.request("cache", () => new Promise(() => {}));
const outcome = held.catch((error) => error.name);
console.log(await locks.request("cache", { steal: true }, () => "stolen"), await outcome);
