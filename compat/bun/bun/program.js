// Behaviour: Bun.env, isMainThread, embeddedFiles and the version names
//
// Prints what the Bun global says of the program that runs.
//

console.log(Bun.env.PATH === process.env.PATH, Bun.isMainThread, Bun.embeddedFiles.length)
console.log(typeof Bun.version, /^[0-9a-f]{40}$/.test(Bun.revision))
console.log(Bun.version === process.versions.bun, Bun.version_with_sha.startsWith("v" + Bun.version))
