//
// Opens a simulated database with an await at its top level. Two modules import it, and both wait
// for the one evaluation of this module.
//

console.log("database.js starts opening")

//
// The records of the simulated database, ready once the await below finishes.
//
export const records = await new Promise((resolve) => {
  setTimeout(() => {
    resolve(["ada", "grace", "edsger"])
  }, 40)
})

console.log("database.js is open")
