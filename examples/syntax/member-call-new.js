// Member access, calls and `new`, with and without arguments, and how they chain.
a.b
a.b.c.d
a[b]
a[b][c]
a["string"]
a[0]
a[b + c]
a.b[c].d
a()
a(b)
a(b, c)
a(b)(c)
a.b()
a[b]()
a().b().c()
new A
new A()
new A(b, c)
new A.B
new A.B()
new A().b
new (a())
new (a.b())()
new new A()()
new new A
new a[b]
new a[b].c()
new (a().b)
a.b.c(d)(e).f[g]
