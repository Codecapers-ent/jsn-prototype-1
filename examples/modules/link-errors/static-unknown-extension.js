//
// Imports a file with an extension node knows no module format for, which its loader refuses with
// ERR_UNKNOWN_FILE_EXTENSION, whatever the file holds, before any module runs.
//

import { note } from "./lib/notes.txt"

console.log(`never printed: ${note}`)
