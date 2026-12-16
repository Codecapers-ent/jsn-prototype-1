exports.done = false;
const a = require("./cycle-a.js");
console.log("in cycle-b, cycle-a done:", a.done);
exports.done = true;
