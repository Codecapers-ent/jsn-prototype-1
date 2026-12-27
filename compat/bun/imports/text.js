// Behaviour: importing a .txt file, and any file as text
//
// The import is the file's text.
//

import text from "./data/note.txt"
import source from "./data/table.toml" with { type: "text" }

console.log(JSON.stringify(text), source.length)
