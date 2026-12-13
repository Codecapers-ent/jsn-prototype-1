//
// Number, parseInt and parseFloat turn text into numbers by different rules: Number reads the whole
// string, while parseInt and parseFloat read a leading part and stop at the first character they
// cannot use.
//

console.log(
  Number("42"),
  Number("  42  "),
  Number(""),
  Number("4 2"),
  Number("0x1F"),
  Number("0b101"),
  Number("0o17"),
)
console.log(
  Number("1e3"),
  Number("-Infinity"),
  Number("infinity"),
  Number(".5"),
  Number("5."),
  Number("1_000"),
)
console.log(
  Number(null),
  Number(undefined),
  Number(true),
  Number([]),
  Number([7]),
  Number([1, 2]),
  Number({}),
)
console.log(Number("-0"), Object.is(Number("-0"), -0), Number("+12"), Number("--1"))
console.log(
  parseInt("42px"),
  parseInt("  -17.9"),
  parseInt("0x1F"),
  parseInt("1F", 16),
  parseInt("z", 36),
)
console.log(
  parseInt("101", 2),
  parseInt("12", 0),
  parseInt("12", 1),
  parseInt("12", 37),
  parseInt(""),
  parseInt("abc"),
)
console.log(
  parseInt("0.0000005"),
  parseInt(0.0000005),
  parseInt("123456789012345678901234567890"),
  parseInt("-0"),
)
console.log(
  parseFloat("3.14abc"),
  parseFloat(".5"),
  parseFloat("-.5e-3x"),
  parseFloat("Infinityx"),
  parseFloat("1e"),
  parseFloat("e1"),
)
console.log(
  parseFloat("0x10"),
  parseFloat("  \n 7"),
  parseFloat("1.7976931348623159e308"),
  parseFloat("2.4703282292062328e-324"),
)
console.log(Number.parseInt === parseInt, Number.parseFloat === parseFloat)
console.log(+"3", -"3", +"", +" ", +"\n\t", +"12abc", ~~"7.9")
