// How the operators group: tighter operators first, left to right except `**`, which groups
// right to left, and `?:` and assignment, which group to the right.
a + b * c
a * b + c
a - b - c
a ** b ** c
;(a ** b) ** c
a / b * c % d
a << b + c
a < b == c < d
a & b | c ^ d
a | b & c
a || b && c
a && b || c
a ?? b ?? c
;(a || b) ?? c
a ?? (b && c)
a ? b : c ? d : e
a ? b ? c : d : e
a = b = c
a += b -= c
a = b ? c : d
a, b = c, d
a + (b, c)
!a + b
typeof a + b
x = (-a) ** 2 + -(a ** 2)
a++ + ++b
a + +b
a - -b
a+++b
a in b instanceof c
new a.b.c
new a().b
new new a()()
a.b.c()
a().b()
