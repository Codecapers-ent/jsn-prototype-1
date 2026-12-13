// Regular expression literals and where a slash starts one. A line that starts with `/`
// continues the line before it, so each statement here ends with `;`.
/abc/;
/a+b*c?/g;
/[/]/;
/[\]/]/;
/\//;
/a/dgimsuy;
/a/v;
/(?<year>\d{4})-(?<month>\d{2})/u;
/[[a-z]&&[^aeiou]]/v;
/\p{Letter}+/u;
x = /=/
x = /=/g
y = a / b / c
z = (a) / 2
w = [/a/, /b/]
f(/x/)
if (/y/.test(s)) t()
v = a ? /p/ : /q/
u = !/r/.test(s)
r = typeof /s/
q = {}/1/g
p = a
/b/g
