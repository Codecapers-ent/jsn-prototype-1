// The name `async` at the start of a for head: a for-in over `async`, a member of `async`, `async`
// in parentheses before `of`, and `async of => {}` as the start of an arrow function.
for (async in {});
for (async.x in o);
for (async.x of o);
for ((async) of x);
for (async of => {};;);
for (async;;);
