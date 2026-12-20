//
// The credential setters: setgroups and initgroups with their argument checks,
// names looked up in the user and group databases, unknown names and what the
// system says to a change, which needs root, so a run prints the same whether it
// is root or not. They are absent on Windows, as node's are, and node:process then
// exports no such names, so they are read from the module namespace, where a missing
// one is undefined, rather than imported by name, which would fail to link there.
//

import * as processModule from "node:process"

const { getgroups, initgroups, setgid, setgroups, setuid } = processModule

const names = ["initgroups", "setgroups", "setuid", "setgid", "seteuid", "setegid"]
console.log(names.map((name) => typeof process[name]).join())
console.log(typeof initgroups, typeof setgroups)

function attempt(label, action) {
  try {
    action()
    console.log(label, "done")
  } catch (error) {
    console.log(label, error.name, error.code, error.code === "EPERM" ? "" : error.message)
  }
}

if (process.platform !== "win32") {
  attempt("setgroups text", () => setgroups("0"))
  attempt("setgroups fraction", () => setgroups([0, 1.5]))
  attempt("setgroups object", () => setgroups([{}]))
  attempt("setgroups unknown", () => setgroups([0, "no-such-group-jsn"]))
  attempt("initgroups object", () => initgroups({}, 0))
  attempt("initgroups negative", () => initgroups("root", -1))
  attempt("initgroups unknown user", () => initgroups(4294967290, 0))
  attempt("initgroups unknown group", () => initgroups("root", "no-such-group-jsn"))
  attempt("setuid unknown", () => setuid("no-such-user-jsn"))
  attempt("setgid unknown", () => setgid("no-such-group-jsn"))
  const before = getgroups()
  attempt("setgroups same", () => setgroups(before))
  console.log(Array.isArray(getgroups()), getgroups().includes(process.getegid()))
}
