// Behaviour: importing a file by its path
//
// An import with { type: "file" } gives a path that Bun.file reads.
//

import path from "./data/note.txt" with { type: "file" }

console.log(path.endsWith("note.txt"), await Bun.file(path).text())
