//
// Exports one name, and not the name that fails-to-link.js imports. It prints a line when it runs,
// which a program that only reaches it through fails-to-link.js never shows.
//

export const present = "present"

console.log("dependency.js runs")
