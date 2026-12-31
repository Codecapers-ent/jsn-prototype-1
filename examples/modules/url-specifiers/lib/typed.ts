//
// A TypeScript module, which node runs once for each URL and `type` attribute it is imported with.
//
console.log(`typed.ts runs as ${import.meta.url.split("/").at(-1)}`)
const runs: string[] = []
export default runs
