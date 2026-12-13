// Every line terminator: line feed, carriage return, the pair, U+2028 and U+2029. Each ends a
// statement that leaves out its `;`, and each counts as one line.
a = 1
b = 2c = 3 d = 4 e = 5
function f() {
  return
  a
}
x = `template
withcarriage returns`
/* block comment
with a new line */ y = 6
// line comment ending at a carriage returnz = 7
