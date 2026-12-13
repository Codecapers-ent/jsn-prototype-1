// Every kind of loop: `for` with each part or none, `for`-`in`, `for`-`of`, `while` and
// `do`-`while`, with `break` and `continue`.
for (;;) break
for (var i = 0; i < 10; i++) {}
for (let i = 0, j = 10; i < j; i++, j--) {}
for (const x = 1; ; ) break
for (i = 0; i < 10; i += 1) continue
for (; i < 10; ) {}
for (i; ; i++) {}
for ((a in b); ; ) {}
for (x = (a in b); ; ) break
for (var key in object) {}
for (let key in object) {}
for (const key in object) {}
for (key in object) {}
for (a.b in object) {}
for (var item of list) {}
for (let item of list) {}
for (const item of list) {}
for (item of list) {}
for (a[0] of list) {}
for (const x of [1, 2, 3]) {}
while (a) {}
while (a) b
while (true) { if (a) break; else continue }
do {} while (a)
do a; while (b)
do { continue } while (false)
do x; while (y) z
for (let of of list) {}
for (async of => 1; ; ) break
for (let in_ in object) {}
for (const [a, b] of map) {}
