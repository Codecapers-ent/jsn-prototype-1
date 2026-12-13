//
// Prints lines for the modules that import it. Two modules import it and it runs once, before
// driver.js, the first of them.
//

console.log("log: runs once, before the first module that imports it")

//
// Prints the line, so the modules that import it share one way to write.
//
export function log(line) {
  console.log(line)
}
