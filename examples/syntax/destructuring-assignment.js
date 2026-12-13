// Assignment patterns, which assign to existing targets: names, members and nested patterns,
// with defaults and rest. An object pattern at the start of a statement is in parentheses.
;[a, b] = [b, a]
;[a, , b] = arr
;[a = 1, b = 2] = arr
;[a.b, c[0], ...d.e] = arr
;[[a, b], { c }] = arr
;[...rest] = arr
;[] = arr
;({ a } = o)
;({ a: b } = o)
;({ a = 1 } = o)
;({ a: b = 1 } = o)
;({ a: { b }, c: [d] } = o)
;({ a: x.y, b: z[0] } = o)
;({ ...rest } = o)
;({ a, ...rest } = o)
;({ [key]: value } = o)
;({ "quoted": q, 3: three } = o)
;({} = o)
x = [a, b] = arr
x = { a } = o
for ([a, b] of pairs) {}
for ({ a, b } of objects) {}
for ([a] in object) {}
for (a.b of list) {}
;[(a), ((b))] = arr
;({ a: (b) } = o)
;({ a: (b.c) } = o)
