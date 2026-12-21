// A generator binds its parameters when it is called, not at its first next(): an error in a
// default or a pattern is thrown by the call, and a default's side effects happen at the call.
// The rest of the body still waits for the first next().

const log = [];

function* counted(start = (log.push("default"), 1), { step } = { step: 2 }) {
  log.push("body");
  yield start;
  yield start + step;
}

const counter = counted();
log.push("called");
console.log([...counter], log.join(" "));

function* strict({ name }) {
  yield name;
}

try {
  strict();
  console.log("no error");
} catch (error) {
  console.log("the call threw", error.name);
}

function* failing(value = (() => { throw new Error("a default failed"); })()) {
  yield value;
}

try {
  failing();
} catch (error) {
  console.log("the call threw", error.message);
}

async function* asyncFailing([first]) {
  yield first;
}

try {
  asyncFailing(null);
} catch (error) {
  console.log("the async generator's call threw", error.name);
}

class Source {
  *values([a, b] = [1, 2]) {
    yield a;
    yield b;
  }

  static async *later(delay = (log.push("static default"), 0)) {
    yield delay;
  }
}

console.log([...new Source().values()], [...new Source().values([3, 4])]);
log.length = 0;
const pending = Source.later();
log.push("after the call");
console.log(log.join(", "));

const object = {
  *pair(x, y = x * 2) {
    yield [x, y];
  },
};
console.log(object.pair(5).next().value);

// The call reads the function's prototype after the parameters.
function* swapped(value = (swapped.prototype = { marker: "replaced" }, 1)) {
  yield value;
}
console.log(Object.getPrototypeOf(swapped()).marker);

// throw() and return() before the first next() never run the body.
function* guarded(value = 1) {
  log.push("guarded body");
  yield value;
}
log.length = 0;
console.log(guarded().return(9), log.length);
try {
  guarded().throw(new Error("thrown in"));
} catch (error) {
  console.log(error.message, log.length);
}

for await (const value of pending) {
  console.log("awaited", value);
}
const early = Source.later(4);
console.log(await early.return("done"), await early.next());
