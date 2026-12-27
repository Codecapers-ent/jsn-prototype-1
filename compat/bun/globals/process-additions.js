// Behaviour: what Bun adds to process
//
// Prints the names a program uses to tell that it runs under Bun.
//

console.log(process.isBun, process.browser, typeof process.versions.bun, process.revision === Bun.revision)
