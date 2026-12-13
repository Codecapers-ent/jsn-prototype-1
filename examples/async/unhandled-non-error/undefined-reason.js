//
// Rejects a promise with no reason at all, so the reason is undefined, and never handles it. The
// program prints the line before the rejection, then ends with exit code 1, and node's message on
// standard error names undefined as the reason.
//

console.log("rejecting with no reason")
new Promise((resolve, reject) => {
  reject()
})
