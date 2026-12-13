// Labeled statements, and `break` and `continue` that name a label.
outer: for (;;) {
  inner: for (;;) {
    if (a) continue outer
    if (b) break inner
    if (c) continue inner
    break outer
  }
}
block: {
  if (a) break block
  b()
}
first: second: while (true) break first
loop: do { continue loop } while (false)
label: if (a) break label
label: { label2: { break label } }
a: b: c: ;
withSwitch: switch (x) { case 1: break withSwitch }
of: for (;;) break of
async: for (;;) break async
