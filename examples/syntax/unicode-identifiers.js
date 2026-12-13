// Identifiers with characters outside ASCII and with `\u` escapes, which stand for one character
// of the name.
const café = 1
const π = Math.PI
const 変数 = "japanese"
const ಠ_ಠ = "kannada"
const $dollar = 1, _underscore = 2, $ = 3, _ = 4
const \u0061bc = 1
const x\u0062z = 2
const \u{63}de = 3
const \u{1D49C} = 4
const 𝒜lphabet = 5
const nameWith\u200Cjoiner = 6
const zeroWidth‍joiner = 7
x = abc + \u0061bc
x = o.\u0061
x = { \u0062: 1 }
x = o.\u0069f
class Escapes { \u0063onstructor() {} #\u0070rivate = 1 }
