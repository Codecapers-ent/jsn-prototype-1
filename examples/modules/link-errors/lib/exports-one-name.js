//
// Exports one name, presentName, and prints a line when it runs, which it never does in the link
// errors, since linking fails before any module runs.
//

console.log("exports-one-name.js runs")

//
// The one name this module exports.
//
export const presentName = "present"
