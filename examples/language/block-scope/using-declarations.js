//
// `using` and `await using` declarations: each value is disposed when its block ends, last
// declared first, however the block ends, and an error thrown while disposing is joined to the
// block's own error in a SuppressedError.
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

{
  using first = open("first"), second = open("second");
  log.push("use " + first.name + " and " + second.name);
}
console.log(log.join(", "));

function read(name) {
  log.length = 0;
  using file = open(name);
  return "read " + file.name;
}
console.log(read("notes"), "then", log.join(", "));

try {
  using broken = { [Symbol.dispose]() { throw new Error("close failed"); } };
  throw new Error("work failed");
} catch (error) {
  console.log(error.name, error.error.message, "over", error.suppressed.message);
}

async function connect() {
  log.length = 0;
  {
    await using connection = {
      async [Symbol.asyncDispose]() {
        await null;
        log.push("disconnect");
      },
    };
    using handle = open("handle");
    log.push("work");
  }
  return log.join(", ");
}
console.log(await connect());
