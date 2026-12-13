// Uses &&, || and ?? to guard calls, supply defaults and pick the first available value.
function greet(user) {
  const name = (user && user.name) || "guest"
  const title = user?.title ?? ""
  return `Hello, ${title && title + " "}${name}`
}
console.log(greet({ name: "Ola", title: "Dr." }))
console.log(greet({ name: "Ben" }))
console.log(greet({ name: "" }))
console.log(greet(null))

const log = []
const isReady = true
isReady && log.push("ran because ready")
!isReady && log.push("never runs")
log.length > 0 || log.push("never runs either")
console.log(log)

function firstAvailable(...sources) {
  return sources.reduce((found, source) => found ?? source, undefined)
}
console.log(firstAvailable(undefined, null, 0, 5), firstAvailable(undefined, null), JSON.stringify(firstAvailable("", "b")))

function retryCount(options) {
  return options.retries ?? options.defaultRetries ?? 3
}
console.log(retryCount({ retries: 0 }), retryCount({ defaultRetries: 1 }), retryCount({}))

const values = [0, 1, "", "x", null]
console.log(values.map(value => value || "empty").join(","))
console.log(values.map(value => value ?? "missing").join(","))
console.log(values.map(value => value && "set").join(","))
