//
// Shows that rejecting never unwraps its reason. Promise.reject(p) and the reject function of
// an executor keep a promise or a thenable reason as it is, without calling its then, while
// resolving with the same promise adopts its value.
//

const inner = Promise.resolve("inner value")

const viaStatic = Promise.reject(inner)
const viaExecutor = new Promise((resolve, reject) => {
  reject(inner)
})

let thenCalls = 0
const thenable = {
  then(resolve) {
    thenCalls += 1
    resolve("thenable value")
  },
}
const withThenable = Promise.reject(thenable)

try {
  await viaStatic
} catch (reason) {
  console.log(`Promise.reject(p) rejects with p itself: ${reason === inner}`)
}
try {
  await viaExecutor
} catch (reason) {
  console.log(`reject(p) in an executor keeps p itself: ${reason === inner}`)
}
try {
  await withThenable
} catch (reason) {
  console.log(`Promise.reject(thenable) keeps the thenable: ${reason === thenable}`)
}
console.log(`the thenable's then was called ${thenCalls} times`)

const adopted = await Promise.resolve(inner)
console.log(`Promise.resolve(p) adopts the value instead: ${adopted}`)
