// `for await` takes only `of`, not `in`.
async function f() { for await (const x in {}) {} }
