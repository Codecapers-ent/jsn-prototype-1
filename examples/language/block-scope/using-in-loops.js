//
// `using` declarations in the head of a loop: in a `for` statement the values are disposed of
// once, when the loop ends, however it ends; in a `for-of` statement each turn's value is disposed
// of at the end of that turn, before the next value is read.
//

const log = [];

function open(name) {
  log.push("open " + name);
  return {
    name,
    [Symbol.dispose]() {
      log.push("close " + name);
    },
  };
}

for (using counter = open("counter"), other = open("other"), i = null; log.length < 6; ) {
  log.push("turn with " + counter.name);
}
console.log(log.join(", "));

log.length = 0;
function* names() {
  log.push("read a");
  yield "a";
  log.push("read b");
  yield "b";
}
for (using resource of [...names()].map(open)) {
  log.push("use " + resource.name);
}
console.log(log.join(", "));

log.length = 0;
for (using resource of ["x", "y", "z"].map(open)) {
  if (resource.name === "y") {
    break;
  }
  log.push("use " + resource.name);
}
console.log(log.join(", "));

log.length = 0;
try {
  for (using resource of [open("w")]) {
    throw new Error("in the body");
  }
} catch (error) {
  log.push("caught " + error.message);
}
console.log(log.join(", "));

log.length = 0;
let using = { of: [1, 2] };
for (using of using.of) {
  log.push("name " + using);
}
console.log(log.join(", "));

async function main() {
  log.length = 0;
  const asyncResource = (name) => ({
    name,
    async [Symbol.asyncDispose]() {
      log.push("async close " + name);
    },
  });
  for (await using resource of [asyncResource("p"), asyncResource("q")]) {
    log.push("use " + resource.name);
  }
  for await (using resource of [Promise.resolve(open("r"))]) {
    log.push("use " + resource.name);
  }
  console.log(log.join(", "));
}
main();
