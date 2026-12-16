// node:timers gives the same timer functions as the globals, and runs them in node's order.
import timers, { setTimeout, setImmediate, setInterval, clearInterval, clearTimeout } from "node:timers";

console.log(setTimeout === globalThis.setTimeout, timers.setImmediate === globalThis.setImmediate, timers.promises === (await import("node:timers/promises")).default);
const cancelled = setTimeout(() => console.log("never runs"), 1);
clearTimeout(cancelled);
setTimeout(() => {
  console.log("timeout");
  setTimeout(() => console.log("second timeout"), 0);
  setImmediate(() => {
    console.log("immediate runs before the next timers");
    // Started here, the interval's first tick comes after the second timeout however slow the
    // machine is, since both wait 1 ms and the second timeout was set first.
    let ticks = 0;
    const interval = setInterval(() => {
      ticks += 1;
      console.log("tick", ticks);
      if (ticks === 3) clearInterval(interval);
    }, 1);
  });
}, 0);
queueMicrotask(() => console.log("microtask"));
