// Conditional expressions and comma-separated sequences.
x = a ? b : c
x = a ? b : c ? d : e
x = a ? b ? c : d : e
x = (a, b)
x = (a, b, c)
x = a ? (b, c) : d
x = a ? b = 1 : c = 2
x = a || b ? c && d : e ?? f
for (a = 1, b = 2; a < b; a++, b--) {}
x = a ? () => b : () => c
x = a ? { b } : [c]
a, b
