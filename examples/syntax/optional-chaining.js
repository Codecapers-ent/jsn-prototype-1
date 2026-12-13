// Optional chaining with `?.`: properties, computed properties, calls and private names. The
// whole chain is one ChainExpression, which parentheses end.
a?.b
a?.[b]
a?.()
a?.b.c
a?.b?.c
a.b?.c.d
a?.[0]?.[1]
a?.b()
a?.b?.()
a.b?.()
a?.()?.()
;(a?.b).c
;(a?.b)()
a?.b.c.d()
x = a?.b ?? c
x = a ?.5 : 1
f(a?.b, c?.[d])
class C { #p; m(o) { return o?.#p ?? o?.q.#p } }
delete a?.b
a?.b[c](d).e
