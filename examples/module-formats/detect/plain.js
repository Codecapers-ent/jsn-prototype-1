if (typeof module === "object") {
  module.exports = { kind: "commonjs" };
  return;
}
module.exports = { kind: "unreachable" };
