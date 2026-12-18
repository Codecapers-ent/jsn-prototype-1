# test-typescript-hello-world.sh

Smoke test for the TypeScript hello-world example in
[examples/typescript/hello-world](../examples/typescript/hello-world): a `main` function that
prints with `console.log` and a template literal, in a folder whose `package.json` gives no
`"type"`, so the file's format is decided from its syntax. Node v26 runs the example, jsn
compiles it, and the executable must match node exactly.
