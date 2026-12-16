exports.done = false;
const b = require("./cycle-b.js");
console.log("in cycle-a, cycle-b done:", b.done);
exports.done = true;
