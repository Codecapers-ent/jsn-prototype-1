// Behaviour: performance.now and performance.mark
//
// performance.now grows, and a mark is recorded by name.
//

const start = performance.now()
await new Promise(resolve => setTimeout(resolve, 5))
console.log(performance.now() > start, typeof performance.timeOrigin)
performance.mark("here")
console.log(performance.getEntriesByName("here")[0].entryType)
