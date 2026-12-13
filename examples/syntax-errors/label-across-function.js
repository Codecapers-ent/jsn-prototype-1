// A label outside a function cannot be the target of a break in it.
outer: for (;;) { function f() { break outer } }
