// Binding patterns in declarations, parameters and catch clauses: defaults, rest, holes and
// nesting.
let { a } = o
let { b, c: d } = o
let { e = 1, f: g = 2 } = o
let { h: { i, j: [k] } } = o
let { ...rest } = o
let { l, ...others } = o
let { ["computed" + key]: m } = o
let { 0: zero, "string key": n, 1.5: p } = o
let {} = o
let [q] = arr
let [r, s] = arr
let [, t] = arr
let [u, , v] = arr
let [, , ] = arr
let [w = 1, [x, y] = [], { z } = {}] = arr
let [first, ...tail] = arr
let [...[nested, more]] = arr
let [...{ length }] = arr
let [] = arr
const { aa, bb = aa } = o, [cc] = arr
var { dd } = o
function withObject({ a, b = 1 }, [c, d], ...[e]) {}
function withDefaults({ a: { b } } = {}, [c] = [1], ...rest) {}
const arrow = ({ x }, [y]) => x + y
try {} catch ({ message }) {}
try {} catch ([firstError]) {}
for (const { key, value } of entries) {}
for (let [index, item] of list) {}
for (var { prop } in object) {}
