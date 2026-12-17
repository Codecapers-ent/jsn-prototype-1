//
// The process's ids and resource readings, and the methods around them: ppid,
// cpuUsage and resourceUsage, umask, chdir and kill with signal 0, printed as
// what stays the same on every system. The user and group ids are numbers away
// from Windows and absent there, as node's are.
//

import { cpuUsage, kill, ppid, resourceUsage, umask } from "node:process"

console.log(typeof ppid, ppid >= 0, typeof process.debugPort)
const cpu = cpuUsage()
console.log(Object.keys(cpu).join(), cpu.user >= 0, cpu.system >= 0)
const since = cpuUsage(cpu)
console.log(since.user >= 0, since.system >= 0)
try {
  cpuUsage({ user: "x", system: 0 })
} catch (error) {
  console.log(error.code)
}
const usage = resourceUsage()
console.log(
  Object.keys(usage).join(),
  usage.userCPUTime >= 0,
  usage.maxRSS >= 0,
  usage.minorPageFault >= 0,
)
console.log(typeof process.constrainedMemory(), typeof process.availableMemory())
console.log(process.allowedNodeEnvironmentFlags instanceof Set)
console.log(typeof process.config.variables, typeof process.report.getReport)
console.log(Object.keys(process.report.getReport()).join())
console.log(process.report.signal, typeof process.finalization.register)

const ids = ["getuid", "geteuid", "getgid", "getegid", "getgroups"]
console.log(ids.map((name) => typeof process[name]).join())
if (process.platform !== "win32") {
  console.log(process.getuid() >= 0, process.getegid() >= 0, Array.isArray(process.getgroups()))
  const mask = umask(0o022)
  console.log(typeof mask, umask(mask) === 0o022, umask("022") === mask)
  try {
    umask("xyz")
  } catch (error) {
    console.log(error.code)
  }
}
console.log(kill(process.pid, 0))
try {
  kill(process.pid, "SIGFOO")
} catch (error) {
  console.log(error.code)
}
try {
  kill(999999999, 0)
} catch (error) {
  console.log(error.code, error.syscall)
}
const here = process.cwd()
process.chdir(".")
console.log(process.cwd() === here)
try {
  process.chdir("no-such-directory-jsn")
} catch (error) {
  console.log(error.code, error.syscall, error.dest)
}
console.log(process.cwd() === here)
