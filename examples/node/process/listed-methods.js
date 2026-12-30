// Calls the process's methods through Object.entries and Object.values without naming any of
// them, so jsn must keep each method's code for a program that lists a module's values, though
// it keeps a module's functions only when something names them (docs/tree-shaking.md).
const wanted = ["up", "time"].join("");
const [, uptime] = Object.entries(process).find(([key]) => key === wanted);
console.log(typeof uptime(), uptime() >= 0);
const functionName = ["wrapped", "C", "wd"].join("");
const listed = Object.values(process).filter((value) => typeof value === "function");
console.log(typeof listed.find((value) => value.name === functionName)());
