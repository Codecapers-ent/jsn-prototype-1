// `switch` with `case` and `default` clauses, empty clauses and fall-through.
switch (a) {}
switch (a) { case 1: }
switch (a) {
  case 1:
  case 2:
    b()
    break
  case "three": {
    c()
    break
  }
  default:
    d()
  case 4:
    e()
}
switch (a) { default: }
switch (a + b) { case c ? d : e: f; case (g, h): i }
switch (x) { case 1: let y = 1; break; case 2: const z = 2 }
