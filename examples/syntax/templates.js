// Template literals: no substitution, substitutions, nesting, escapes and lines.
``;
`plain`;
`a${b}c`;
`${a}${b}${c}`;
`outer ${`inner ${deep} inner`} outer`;
`line one
line two`;
`escapes \n \t \x41 \u0041 \u{1F600} \` \$ \{ \\`;
`dollar $ and brace { and $\{not}`;
`${{ a: 1 }.a}`;
`${a + b * c}`;
`${function () { return `x` }()}`;
`\
continued`;
`\0`;
