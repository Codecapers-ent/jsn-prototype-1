// Parentheses, which group an expression and leave no node of their own.
x = (a)
x = ((a))
x = (a + b) * c
x = (a, b)
x = (function () {})
x = (class {})
x = ({})
x = ([])
x = (a = 1)
x = (a) => a
x = (a).b
x = (a)()
x = (a)[0]
;(a)
;({ a } = b)
;[(a)] = b
x = (() => {})()
x = (a?.b)
x = (a ?? b) || c
x = a ?? (b || c)
x = (-a) ** 2
x = (await a)
