// setImmediate's Immediate: ref, unref and hasRef, and what an unreferenced one keeps alive.
const kept = setImmediate(() => {
  console.log("kept ran", kept.hasRef())
  // Unreferenced, but a timer keeps the loop turning, so it runs.
  const loose = setImmediate(() => console.log("loose ran while a timer waits"))
  console.log(loose.unref() === loose, loose.hasRef(), loose.ref() === loose, loose.hasRef())
  loose.unref().unref()
  setTimeout(() => {
    console.log("timer")
    const cleared = setImmediate(() => console.log("never"))
    clearImmediate(cleared)
    console.log("cleared", cleared.hasRef(), cleared.ref().hasRef())
    console.log("ran", kept.ref().hasRef())
    // Nothing else is left: the program ends without running it.
    setImmediate(() => console.log("not run")).unref()
  }, 20)
})
console.log("queued", kept.hasRef())
process.on("exit", () => console.log("exit"))
