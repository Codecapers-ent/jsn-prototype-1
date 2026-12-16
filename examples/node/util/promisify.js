// util.promisify and util.callbackify turn callback functions into ones that give promises, and
// back, with custom promisified forms such as setTimeout's.
import util from "node:util";

function later(value, callback) {
  setTimeout(() => callback(null, value * 2), 1);
}
console.log(await util.promisify(later)(21));

function failing(callback) {
  callback(new Error("boom"));
}
try {
  await util.promisify(failing)();
} catch (error) {
  console.log("rejected", error.message);
}
console.log(await util.promisify(setTimeout)(1, "from setTimeout"));

function custom() {}
custom[util.promisify.custom] = () => Promise.resolve("custom form");
console.log(util.promisify(custom) === custom[util.promisify.custom], await util.promisify(custom)());

const callbackStyle = util.callbackify(async (value) => value + 1);
console.log(callbackStyle.name, callbackStyle.length);
await new Promise((resolve) => callbackStyle(1, (error, result) => resolve(console.log(error, result))));
await new Promise((resolve) =>
  util.callbackify(async () => {
    throw null;
  })((error) => resolve(console.log(error.code, error.message, error.reason))),
);
try {
  util.promisify(1);
} catch (error) {
  console.log(error.code, error.message);
}
