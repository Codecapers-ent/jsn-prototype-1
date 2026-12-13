// Words that are keywords only in some places, used as names everywhere else.
let async = 1, of = 2, get = 3, set = 4, from = 5, as = 6, target = 7, meta = 8
async = async + of
x = get + set + from + as + target + meta
async()
async(a, b)
x = async
x = async.of
x = { of, as }
function f(async, of) { return async + of }
for (of of []) {}
for (async.x of []) {}
for (const from of []) {}
of: for (;;) break of
class C { static async; get; set; static; of() {} }
