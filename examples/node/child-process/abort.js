// Ending a child with an AbortSignal. The spawn starts once exec has reported, so the
// order of the lines does not depend on which child the system ends first.
import { exec, spawn } from "node:child_process";

const controller = new AbortController();
controller.abort();
console.log("aborted:", controller.signal.aborted);
exec("sleep 5", { signal: controller.signal }, (error, stdout) => {
  console.log("exec aborted:", error.name, error.code, JSON.stringify(stdout));
  const child = spawn("sleep", ["5"], { signal: controller.signal });
  child.on("error", (error) => {
    console.log("spawn aborted:", error.name, error.code);
  });
  child.on("close", (code, signal) => {
    console.log("close:", code, signal);
  });
});
