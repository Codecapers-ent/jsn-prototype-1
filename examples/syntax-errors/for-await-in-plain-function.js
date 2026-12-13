// `for await` stands only where `await` can.
function f() { for await (const x of y) {} }
