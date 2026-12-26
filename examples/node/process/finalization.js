//
// process.finalization: register and registerBeforeExit call back with the object and the
// event's name, through an onExit or onBeforeExit listener that each event has only while it
// holds a registration, so a program's own listeners added later run after them.
//
const a = { name: "a" }, b = { name: "b" }, c = { name: "c" };
console.log(process.listenerCount("exit"), process.listenerCount("beforeExit"));
const fin = process.finalization;
console.log(fin === process.finalization, Object.keys(fin), fin.register.name, fin.register.length, fin.unregister.length);
fin.register(a, (obj, event) => console.log("exit callback", obj.name, event));
const off = fin.registerBeforeExit(b, (obj, event) => console.log("beforeExit callback", obj.name, event));
fin.registerBeforeExit(c, (obj, event) => console.log("beforeExit callback", obj.name, event));
console.log(process.listenerCount("exit"), process.listenerCount("beforeExit"), off.name, off.length);
console.log(process.listeners("exit").map((f) => f.name), process.listeners("beforeExit").map((f) => f.name));
off();
process.on("exit", () => console.log("user exit listener"));
process.on("beforeExit", () => console.log("user beforeExit listener"));
try { fin.register(1, () => {}); } catch (e) { console.log(e.code, e.message); }
