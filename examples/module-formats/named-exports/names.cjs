//
// Gives its exports by assignment and by property definitions.
//
exports.one = 1;
exports["two"] = 2;
Object.defineProperty(exports, "three", { enumerable: true, value: 3 });
