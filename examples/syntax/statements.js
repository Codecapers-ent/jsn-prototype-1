// Blocks, empty statements, expression statements, `if`, `throw`, `debugger` and `return`.
{}
{ a; b }
{ { nested } }
;
;;
a
a; b
if (a) b
if (a) b; else c
if (a) { b } else { c }
if (a) b
else if (c) d
else e
if (a) if (b) c; else d
if (a) {} else if (b) {} else {}
if (a) ; else ;
throw error
throw new Error("message")
debugger
debugger;
function returns() {
  return
  return;
  return a
  return a, b
  return (a)
  return {}
}
