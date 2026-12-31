//
// Gives its value after a top-level await.
//

export const value = await new Promise((resolve) => setTimeout(resolve, 10, "slow"))

console.log(`slow-value.js has its value: ${value}`)
