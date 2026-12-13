// Automatic semicolon insertion: a new line, `}` or the end of the file ends a statement that
// leaves out its `;`, and the restricted productions end at a new line.
a = 1
b = 2
c = a
++b
d = a
--b
function f() {
  return
  a + b
}
function* g() {
  yield
  a
}
for (;;) {
  break
  label
}
for (;;) {
  continue
  label
}
x = y
(z)
x = y
[0]
x = y
`template`
x = y
+ z
x = y
.member
x = async
function h() {}
x = a
? b
: c
throw new Error(
  "message"
)
do {} while (false) after()
let i = 1
{ i }
var j = 1; var k = 2
if (a) b
else c
l = () => {}
m = n
last = "no newline at the end"