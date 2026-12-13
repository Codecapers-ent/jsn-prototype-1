// Tagged templates, whose escapes may be invalid, which leaves out the cooked value.
tag``
tag`plain`
tag`a${b}c${d}e`
a.b`member tag`
a[0]`computed tag`
f()`call tag`
tag`\unicode and \u{FFFFFFFF} and \xZ and \01`
tag`\u{` + tag`\u00` + tag`\x`
tag`first``second`
new Tag`x`
String.raw`C:\path\to\file`
