// An async generator's `return value` awaits the value where the statement stands, inside any
// try block around it, while a bare return and the end of the body await nothing, so they finish
// a turn sooner.
const log = [];

async function* implicit() {}
async function* bare() {
  return;
}
async function* explicit() {
  return undefined;
}
async function* caught() {
  try {
    return Promise.reject(new Error("rejected return"));
  } catch (error) {
    log.push("caught " + error.message);
    return 7;
  } finally {
    log.push("finally");
  }
}
async function* resolved() {
  return Promise.resolve(9);
}

for (const [name, make] of Object.entries({ implicit, bare, explicit, caught, resolved })) {
  make().next().then((result) => log.push(name + " " + JSON.stringify(result)));
}

let ticks = Promise.resolve();
for (let tick = 0; tick < 5; tick++) {
  ticks = ticks.then(() => log.push("tick " + tick));
}
ticks.then(() => console.log(log.join("\n")));
