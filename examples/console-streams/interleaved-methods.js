//
// log, info and debug write to standard output, while error, warn and a failed assert write to
// standard error. The lines alternate between the two streams, so the order of the combined
// output shows that each call writes its line before the next call runs.
//

console.log("1: log to standard output")
console.error("2: error to standard error")
console.info("3: info to standard output")
console.warn("4: warn to standard error")
console.debug("5: debug to standard output")
console.assert(false, "6: a failed assert, with %s", "a format argument")
console.assert(true, "a passing assert prints nothing")
console.log("7: log with %d and %s", 42, "text")
console.error("8: error with %d and %s", 7, "text")
console.assert(false)
console.assert(false, { an: "object" }, [1, 2])
console.log("9: last line")
