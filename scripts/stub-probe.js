//
// The code every stub probe starts with. A compatibility check writes one probe for each of its
// programs: this file, then a loop that finds each documented function and passes it to `probe`,
// then `finishProbe()`. A name that exists with the reference's type can still be a stub: a
// function jsn defines with that name and length that throws ERR_NOT_IMPLEMENTED whenever it is
// called, such as crypto.generateKeyPair until jsn has asymmetric keys. Such a name must not pass,
// so jsn runs the probes, and node and Bun never do. compat_probe_stubs in compat-lib.sh runs them.
//

// The few functions that end or copy the program when called with no arguments. compat-lib.sh adds
// the name a probe stopped at to this line before it runs the probe again.
const skip = new Set(["process.exit", "process.abort", "process.reallyExit",
  "cluster.fork"]);

// Writes a line through the standard output's own write method, kept before any call, since a call
// such as console.group changes what console.log writes.
const write = process.stdout.write.bind(process.stdout);
const say = line => write(line + "\n");
process.on("unhandledRejection", () => {});
process.on("uncaughtException", () => {});

const notImplemented = error => error !== null && typeof error === "object" &&
  error.code === "ERR_NOT_IMPLEMENTED";

// Whether a call throws an error whose code is ERR_NOT_IMPLEMENTED, or gives a promise that rejects
// with one within a moment.
async function stubbed(run) {
  try {
    const result = run();
    if (result !== null && typeof result === "object" && typeof result.then === "function") {
      let reason;
      await Promise.race([Promise.resolve(result).then(() => {}, error => { reason = error; }),
        new Promise(resolve => setTimeout(resolve, 20))]);
      return notImplemented(reason);
    }
  } catch (error) {
    return notImplemented(error);
  }
  return false;
}

// Calls a function with no arguments, and constructs it with none, and prints `STUB <tab> <name>`
// when either finds a stub. jsn's stubs throw before they look at their arguments, so a call with
// none reaches them, and a function that works throws an argument error or returns, whatever its
// arguments. It prints `TRY <tab> <name>` before each call, so a probe that ends early shows where.
async function probe(name, holder, value) {
  if (skip.has(name) || typeof value !== "function") {
    return;
  }
  say("TRY\t" + name);
  if (await stubbed(() => Reflect.apply(value, holder, [])) ||
    await stubbed(() => Reflect.construct(value, []))) {
    say("STUB\t" + name);
  }
}

// Says the probe reached its end, and ends the program, which a call may have left waiting.
function finishProbe() {
  say("DONE");
  process.exit(0);
}
