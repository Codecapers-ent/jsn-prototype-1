// for await over a sync iterator takes the turns of the async-from-sync iterator: each value is
// resolved as a promise and then awaited, and a value that is a rejected promise closes the
// iterator before the loop sees the error.
const log = [];

async function values() {
  log.push("start");
  for await (const value of [1, Promise.resolve(2)]) {
    log.push("value " + value);
  }
  log.push("end");
}

function* rejecting() {
  try {
    yield 1;
    yield Promise.reject(new Error("rejected value"));
    yield 3;
  } finally {
    log.push("closed");
  }
}

async function rejected() {
  try {
    for await (const value of rejecting()) {
      log.push("got " + value);
    }
  } catch (error) {
    log.push("caught " + error.message);
  }
}

async function early() {
  for await (const value of rejecting()) {
    log.push("first " + value);
    break;
  }
}

values();
rejected();
early();

let ticks = Promise.resolve();
for (let tick = 0; tick < 10; tick++) {
  ticks = ticks.then(() => log.push("tick " + tick));
}
ticks.then(() => console.log(log.join("\n")));

// A sync iterator whose next throws, gives no object, or whose result's done or value
// getter throws, is closed before the loop sees the error, as node does.
function brokenIterable(name, next) {
  return {
    [Symbol.iterator]() {
      return {
        next,
        return() {
          log.push(name + " return");
          return {};
        },
      };
    },
  };
}

async function broken(name, next) {
  try {
    for await (const value of brokenIterable(name, next)) {
      log.push(name + " got " + value);
    }
  } catch (error) {
    log.push(name + " caught " + error.constructor.name);
  }
}

broken("throws", () => {
  throw new Error("next");
});
broken("primitive", () => 5);
broken("done getter", () => ({
  get done() {
    throw new Error("done");
  },
}));
broken("value getter", () => ({
  done: false,
  get value() {
    throw new Error("value");
  },
}));
