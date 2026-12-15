// Behaviour: os
//
// Reports facts about the machine in the types node gives.
//

import os from "node:os"

console.log(os.EOL === "\n" || os.EOL === "\r\n", typeof os.hostname(), typeof os.tmpdir())
console.log(os.cpus().length > 0, os.totalmem() > os.freemem(), typeof os.uptime())
console.log(["linux", "darwin", "win32"].includes(os.platform()), typeof os.arch())
console.log(typeof os.homedir(), typeof os.userInfo().username, os.endianness())
