// The word `async` as a plain name: before an operator such as `in` or `instanceof`, in member
// access and calls (also with the `(` on the next line), and as an assignment target. A line
// break after `async` and before a name ends the statement, so `async` there starts no async arrow
// function. Beside them are the async arrow functions and the async function it does start.
async in o
async instanceof Object
async + 1
async
async.x
async[0]
async()
async
()
x = async
x = async in o ? async instanceof Object : async
async ? 1 : 2
async = 1
;(async)
;[async in o, async instanceof Object]
for (async in o);
for (async; async instanceof Object;);
async
x => x
async (x) => x
async x => x
x = async function () {}
