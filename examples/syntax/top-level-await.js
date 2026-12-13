// `await` at the top level of a module, outside any function.
await promise
const value = await load()
for await (const item of stream) {}
if (await check()) {}
await Promise.all([a, b])
export const exported = await compute()
x = await (await nested)
try { await risky() } catch { await recover() } finally { await cleanup() }
{ await inBlock }
label: await labeled
