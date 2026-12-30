# visit-server.mjs

Starts a program that serves `http://localhost:3000`, sends it requests one after another, prints what the program printed and each answer, and stops the program. [test-getting-started.sh](test-getting-started.md) runs the guides' servers with it under node and as executables, and compares what the two print.

```sh
node scripts/visit-server.mjs "GET /notes" 'POST /notes {"text":"Hello"}' -- node server.ts
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<request>...` | Yes | One or more requests: a method, a path and, after a second space, a body. |
| `-- <program> [<argument>...]` | Yes | The program to start, in the current folder, and its arguments. |

It waits for the program's first line of output, which says that it listens. For each answer it prints the request, the status and the content type on one line, and the body after it. What the program writes to standard error goes to this script's. It exits with code 1, and stops the program, when the program ends or can't be reached before every request has its answer, or when that takes more than 30 seconds.
