// util.debuglog: scripts/test-node-util.sh runs the examples with NODE_DEBUG set to
// jsnexample,jsnwild*, so the sections it names write to process.stderr and the others do not.
// The lines are collected through a replaced process.stderr.write, with the process id taken
// out, since node's and the executable's differ.
import util from "node:util";

const lines = [];
const write = process.stderr.write;
process.stderr.write = (text) => {
  lines.push(text.replace(/ \d+: /, " <pid>: "));
  return true;
};

console.log(process.env.NODE_DEBUG);
const log = util.debuglog("jsnexample", (debug) => {
  lines.push(`cb ${typeof debug} ${debug.name} ${debug.enabled}`);
});
console.log(log.name, log.length, log.enabled);
log("hello %s %d", "world", 5);
log({ nested: { list: [1, 2] } }, "and", 3n);
log();

const wild = util.debuglog("JsnWildCard");
wild("matched by the wildcard");
console.log(wild.enabled);

const off = util.debuglog("other");
console.log(off("not written"), off.enabled);

process.env.NODE_DEBUG = "other";
const late = util.debuglog("other");
late("still not written");
console.log(late.enabled);

try {
  console.log(util.debuglog(undefined).enabled);
} catch (error) {
  console.log(error.name);
}
console.log(util.debug === util.debuglog);

process.stderr.write = write;
for (const line of lines) {
  console.log(JSON.stringify(line));
}
