//
// RegExp[Symbol.species] is a built-in getter that returns its this value, so RegExp methods
// that build a new RegExp (split and matchAll) build one of the receiver's class.
// RegExp.prototype.compile (Annex B) resets an existing RegExp in place to a new pattern and flags.
//

const speciesGetter = Object.getOwnPropertyDescriptor(RegExp, Symbol.species)
console.log(typeof speciesGetter.get, speciesGetter.set, speciesGetter.configurable)
console.log(speciesGetter.enumerable, speciesGetter.get.name)
console.log(RegExp[Symbol.species] === RegExp)
const marker = {}
console.log(speciesGetter.get.call(marker) === marker, speciesGetter.get.call(7))

// A subclass inherits the getter, so its species is the subclass itself.
class LoggingRegExp extends RegExp {}
console.log(LoggingRegExp[Symbol.species] === LoggingRegExp)

// compile replaces the pattern and flags, resets lastIndex and returns the same object.
const re = /a+/g
re.lastIndex = 3
const returned = re.compile("b+", "i")
console.log(returned === re, re.source, re.flags, re.lastIndex)
console.log(re.test("xBBy"), re.exec("aBbc")[0])

// With a RegExp as the pattern, compile copies its source and flags.
re.compile(/c(d)/gm)
console.log(re.source, re.flags, re.global, re.multiline, re.ignoreCase)
console.log("cd cd".replace(re, "[$1]"))

// With no arguments, the pattern becomes the empty pattern and the flags become empty.
re.compile()
console.log(re.source, JSON.stringify(re.flags), re.test("anything"))

// A RegExp pattern with flags given too is a TypeError, and bad flags are a SyntaxError.
try {
  re.compile(/x/, "g")
} catch (error) {
  console.log(error instanceof TypeError)
}
try {
  re.compile("x", "gg")
} catch (error) {
  console.log(error instanceof SyntaxError)
}
console.log(re.source, JSON.stringify(re.flags))
