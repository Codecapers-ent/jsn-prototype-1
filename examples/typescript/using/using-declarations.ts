//
// `using` declarations: each value's Symbol.dispose method runs when its block ends, last
// declared first, however the block ends.
//

interface Named extends Disposable {
  readonly name: string;
}

const log: string[] = [];

function open(name: string): Named {
  log.push("open " + name);
  return {
    name,
    [Symbol.dispose](): void {
      log.push("close " + name);
    },
  };
}

{
  using first: Named = open("first"), second = open("second");
  log.push("use " + first.name + " and " + second.name);
}
console.log(log.join(", "));

function read(name: string): string {
  log.length = 0;
  using file = open(name);
  return "read " + file.name;
}
console.log(read("notes"), "then", log.join(", "));

log.length = 0;
for (let round = 0; round < 3; round++) {
  using lock = open("lock " + round);
  if (round === 0) {
    continue;
  }
  if (round === 1) {
    break;
  }
}
console.log(log.join(", "));

log.length = 0;
function* counter(): Generator<number> {
  using resource = open("generator");
  yield 1;
  yield 2;
}
for (const value of counter()) {
  log.push("value " + value);
  break;
}
console.log(log.join(", "));

{
  using nothing = null, missing = undefined;
  console.log("null and undefined are skipped:", nothing, missing);
}

let using = "a name";
console.log("`using` is still a name:", using);
