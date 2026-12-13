// The cases of a switch share one scope, so a let name is declared once in it.
switch (x) { case 1: let a; case 2: let a }
