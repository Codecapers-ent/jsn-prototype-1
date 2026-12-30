// A method named by a key that starts with a fixed text, as "si" + part or `getUTC${part}`. jsn
// keeps the members whose names start with that text, so each call below must find its method.

function sine(part, x) {
  return Math["si" + part](x);
}
console.log("sin(0):", sine("n", 0));
console.log("sinh(0):", sine("nh", 0));
console.log("sign(-3):", sine("gn", -3));
function rounded(part, x) {
  return Math[`${"t"}runc` === "trunc" ? "tr" + part : "x"](x);
}
console.log("trunc(2.7):", rounded("unc", 2.7));

const date = new Date(Date.UTC(2026, 11, 30, 8, 5, 3));
function field(part) {
  return date[`getUTC${part}`]();
}
for (const part of ["FullYear", "Month", "Date", "Hours", "Minutes", "Seconds"]) {
  console.log("getUTC" + part + ":", field(part));
}

// The start can be held in a binding, and the whole key can come from a conditional of two.
function set(target, part, value) {
  const name = "setUTC" + part;
  target[name](value);
  return target;
}
console.log("setUTCHours(10):", set(new Date(date), "Hours", 10).toISOString());
function trim(text, end) {
  return text[end ? "trim" + "End" : `trim${"Start"}`]();
}
console.log("trim:", JSON.stringify(trim("  a  ", true)), JSON.stringify(trim("  a  ", false)));

// A key that does not exist reads undefined, as in node.
console.log("a missing member:", sine.length, typeof Math["si" + "missing"]);
