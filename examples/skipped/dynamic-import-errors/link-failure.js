//
// Loads with import() a module that fails to link: it imports a name that its dependency does not
// export. Linking happens before any module of the graph runs, so neither the failing module nor
// its dependency prints anything, and the promise rejects with a SyntaxError. The program goes on
// after the rejection, and a second import() of the same module rejects the same way.
//

console.log("link-failure.js starts")

try {
  await import("./lib/fails-to-link.js")
  console.log("never printed")
} catch (error) {
  console.log(`the first import() rejected with a ${error.name}`)
}

await import("./lib/fails-to-link.js").then(
  () => console.log("never printed"),
  (error) => console.log(`the second import() rejected with a ${error.name}`),
)

console.log("link-failure.js goes on after the rejections")
