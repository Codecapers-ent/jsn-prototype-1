//
// Subclasses Promise and shows which methods give instances of the subclass. then, catch and
// finally on a subclass instance return the subclass, and so do the static methods resolve,
// reject, all, allSettled, any, race and withResolvers when called on the subclass.
// Promise.resolve returns its argument itself only when the argument's constructor is the one it
// was called on. Promise.try is left out, because node v26 does not have it.
//

class Tracked extends Promise {}

//
// Returns the name of the class a promise was made by, or "not a promise".
//
function kind(value) {
  if (value instanceof Tracked) {
    return "Tracked"
  }
  if (value instanceof Promise) {
    return "Promise"
  }
  return "not a promise"
}

const tracked = new Tracked((resolve) => {
  resolve("first value")
})
console.log(`new Tracked: ${kind(tracked)}`)
console.log(`then: ${kind(tracked.then((value) => value))}`)
console.log(`catch: ${kind(tracked.catch(() => "never"))}`)
console.log(`finally: ${kind(tracked.finally(() => {}))}`)

const native = Promise.resolve(1)
console.log(`Promise.resolve(native) === native: ${Promise.resolve(native) === native}`)
console.log(`Promise.resolve(tracked) === tracked: ${Promise.resolve(tracked) === tracked}`)
console.log(`Promise.resolve(tracked) is a ${kind(Promise.resolve(tracked))}`)
console.log(`Tracked.resolve(tracked) === tracked: ${Tracked.resolve(tracked) === tracked}`)
console.log(`Tracked.resolve(native) === native: ${Tracked.resolve(native) === native}`)

const rejected = Tracked.reject(new Error("rejected on purpose"))
console.log(`Tracked.reject: ${kind(rejected)}`)
rejected.catch(() => {})
console.log(`Tracked.all: ${kind(Tracked.all([1, 2]))}`)
console.log(`Tracked.allSettled: ${kind(Tracked.allSettled([1]))}`)
console.log(`Tracked.any: ${kind(Tracked.any([1]))}`)
console.log(`Tracked.race: ${kind(Tracked.race([1]))}`)

const resolvers = Promise.withResolvers.call(Tracked)
console.log(`Promise.withResolvers.call(Tracked): ${kind(resolvers.promise)}`)
console.log(`Tracked.withResolvers: ${kind(Tracked.withResolvers().promise)}`)
resolvers.resolve("resolved from outside")

const values = await Tracked.all([tracked, resolvers.promise, 3])
console.log(`Tracked.all resolved to: ${JSON.stringify(values)}`)
