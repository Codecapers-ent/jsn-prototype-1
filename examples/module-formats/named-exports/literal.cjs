//
// Exports an object literal, with the names of names.cjs spread into it.
//
const first = "first";
module.exports = { first, "second": first, ...require("./names.cjs") };
