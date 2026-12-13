// Updates values with ||=, &&= and ??=, which assign only when they need to.
const options = { title: "", count: 0, name: "kept", cache: null, enabled: true }
options.title ||= "Untitled"
options.count ||= 10
options.name ||= "replaced"
console.log(options.title, options.count, options.name)

options.cache ??= new Map()
options.count ??= 99
console.log(options.cache instanceof Map, options.count)

options.enabled &&= "yes, and now a string"
options.missing &&= "never set"
console.log(options.enabled, "missing" in options)

const log = []
const watched = {
  _value: "set",
  get value() {
    log.push("get")
    return this._value
  },
  set value(next) {
    log.push("set")
    this._value = next
  },
}
watched.value ||= "other"
console.log("||= on a truthy value only reads:", log.join(","))
log.length = 0
watched.value &&= "changed"
console.log("&&= on a truthy value reads then writes:", log.join(","), watched._value)

const counts = {}
for (const word of ["a", "b", "a", "c", "a"]) {
  counts[word] ??= 0
  counts[word]++
}
console.log(counts)

const groups = {}
for (const [group, item] of [["fruit", "apple"], ["veg", "leek"], ["fruit", "fig"]]) {
  ;(groups[group] ??= []).push(item)
}
console.log(groups)

const constant = "fixed"
try {
  constant ||= "never"
  console.log("no assignment happens, so no error:", constant)
} catch (error) {
  console.log("unexpected", error.name)
}
