# Running programs and scripts: jsn run

`jsn run` runs a program straight from its source, and runs the scripts in `package.json`. This doc covers both, live reload, and how a program starts fast. To write an executable instead, use `jsn main.ts app`, as the [README](../README.md#use) shows.

## Run a program

```sh
jsn run main.ts
jsn run main.ts --port 3000
```

jsn compiles the program to machine code and runs it, with no executable left behind. The file can be JavaScript or TypeScript, in any of the forms [module-formats.md](module-formats.md) lists. TypeScript's types are erased without being checked, as Node.js and Bun do.

The program runs as it does in Node.js:

- `process.argv` holds the path of `jsn`, the path of the file, then the program's arguments. An executable has no file to name, so its arguments start one place earlier, at `process.argv[1]`. `parseArgs()` from `node:util` finds the program's arguments in both.
- It reads the terminal's input, gets its signals, and writes to its output directly.
- `jsn run` exits with the program's exit code. A compile error gives exit code 1, before any of the program runs.

### jsn's options and the program's

jsn reads its own options before the file, or straight after it. The first argument after the file that jsn doesn't know, and everything after that, belongs to the program:

| Command | What the program gets |
| --- | --- |
| `jsn run main.ts --watch` | Nothing. `--watch` is jsn's. |
| `jsn run main.ts --port 3000` | `--port 3000` |
| `jsn run --watch main.ts --port 3000` | `--port 3000` |
| `jsn run main.ts -- --watch` | `--watch` |

| Option | What it does |
| --- | --- |
| `--watch` | Runs the program again when a file it uses changes. |
| `--watch-kill-signal <signal>` | With `--watch`, the signal whose handlers run before a restart. The default is `SIGTERM`. |
| `--no-clear-screen` | With `--watch`, keeps the output of the runs before. |
| `--env-file <file>` | Sets environment variables from a file before the program starts. Can be repeated. |
| `--if-present` | Exits with code 0 when the file or script isn't there. |
| `--error-format <full or short>` | How compile errors are printed, as [errors.md](errors.md) explains. |

## Live reload

```sh
jsn run main.ts --watch
```

jsn runs the program and watches every file it uses: the entry file, everything it imports, and the data files it imports. When one changes, jsn compiles the changed file, stops the program and starts it again with the same arguments and environment. A file that didn't change is not compiled again, so a reload takes about as long as a start.

- **The restart is a new process.** Nothing is left over from the run before. The handlers the program registered for `SIGTERM` run first, so it can close its connections.
- **A mistake doesn't end the watch.** After a compile error, an uncaught error or a normal exit, jsn shows what happened and waits for the next change.
- **Saving several files at once** gives one restart.

The operating system tells jsn about each change, so watching costs nothing while nothing changes. `jsn test --watch` works the same way for [tests](test-runner.md#watch-mode).

## How it starts fast

A program run with `jsn run` starts at least as fast as under Node.js or Bun, compile time included. [performance.md](performance.md#starting-a-program) gives the target. jsn gets there by compiling only what the program is about to run:

```mermaid
flowchart TD
    start["jsn run main.ts"] --> parse["Parse the entry file and its static imports,<br>on every core, and link their names"]
    parse -->|"a syntax error or a missing export"| error["Report it. Nothing runs."]
    parse --> entry["Compile the entry file.<br>Every other file is a stub"]
    entry --> running["The program runs"]
    entry --> background["Compiler threads compile<br>the other files"]
    running --> stub{"It reaches a stub"}
    stub -->|"already compiled"| go["Run the file"]
    stub -->|"not yet"| now["Compile it now"] --> go
    background --> cache[("Cache of<br>compiled files")]
    now --> cache
    cache -->|"the next run"| entry
```

1. **Static imports are read first.** jsn parses the entry file and every file it imports statically, and links their exports. So a syntax error or a missing export is reported before the first line runs, as in Node.js.
2. **Only the entry file is compiled before the start.** Each `import` and `require` of another file is a stub that stands for it.
3. **A file is compiled when its stub is reached.** A static import's stub is reached when it is that module's turn to run, and that of a `require()` or an `import()` when the call runs. Modules run in the same order as in Node.js.
4. **The other files are compiled in the background.** Compiler threads work through them while the program runs, the ones it needs soonest first, so most stubs are ready when the program gets to them.
5. **Compiled files are kept.** The cache is in the user's cache folder, and each entry belongs to the file's content, the version of jsn and the processor. An unchanged file is compiled once, for `jsn run` and `jsn test` alike.

An executable that `jsn main.ts app` writes has none of this: every file is compiled ahead of time and it holds no compiler, as [how-it-works.md](how-it-works.md) explains. A program finds the same modules and gives the same results either way, but for [`process.argv`](#run-a-program). An `import()` whose name is worked out at run time finds the files the program also names with a literal, in both, as [module-formats.md](module-formats.md#import-and-computed-specifiers) explains.

## package.json scripts

```json
{
  "scripts": {
    "dev": "jsn run src/server.ts --watch",
    "build": "jsn src/server.ts dist/server",
    "prebuild": "rm -rf dist"
  }
}
```

```sh
jsn run            # list the scripts
jsn run dev        # run one
```

- `jsn run build` runs `prebuild`, `build` and `postbuild`, the ones that are there. When one fails, jsn stops with its exit code.
- The scripts find the commands of installed packages, because every `node_modules/.bin` from the package's folder up is on their `PATH`.
- Everything after the script's name goes to the script. jsn's own options come before it: `jsn run --silent build --minify` gives `--minify` to the script.
- On Linux and macOS a script runs in the first of `bash`, `sh` and `zsh` that is there. On Windows it runs in Bun's shell language, so scripts with `&&`, `rm -rf` and environment variables work there too. `--shell system` or `--shell bun` picks one.

### What a name means

`jsn run <name>` takes the first of these that is there:

1. a script in `package.json`;
2. a source file;
3. a command an installed package gives, such as `jsn run eslint`;
4. a system command.

A name that starts with `./` or `/` is always a file. A package's command whose first line asks for `node` runs in Node.js. `--jsn` runs it with jsn instead.

### Several packages at once

In a [workspace](package-manager.md#workspaces), `--filter` runs a script in every package a pattern selects:

```sh
jsn run --filter '*' build
jsn run --filter 'web...' build          # web and what it depends on
jsn run --filter '...^ui' test           # what depends on ui
jsn run --filter '*' --filter '!docs' lint
```

| Pattern | Selects |
| --- | --- |
| `api`, `@acme/*` | The packages whose name matches. `*` doesn't match a `/`. |
| `./packages/api`, `./packages/**` | The packages in the matching folders. |
| `{packages}` | Every package in that folder or below it. |
| `web...` | `web` and the packages in the workspace it depends on, directly or not. |
| `web^...` | Only the packages `web` depends on. |
| `...ui` | `ui` and the packages that depend on it, directly or not. |
| `...^ui` | Only the packages that depend on `ui`. |
| `!docs` | Takes `docs` out of what the other patterns select. |

The scripts run at the same time, but a package waits until the script has finished in the packages it depends on. Packages without the script are passed over. When no selected package has it, the command fails.

| Option | What it does |
| --- | --- |
| `--filter <pattern>`, `-F` | Runs the script in each package the pattern selects. Can be repeated. |
| `--workspaces` | Runs the script in every package of the workspace. |
| `--parallel` | Runs several scripts at once, and starts each line of output with the script's name, after the package's when there are several: `api:build \| ...`. |
| `--sequential` | The same, one after another. |
| `--no-exit-on-error` | With `--parallel` or `--sequential`, runs the other scripts to the end when one fails. |
| `--if-present` | With `--workspaces` or `--filter`, passes over packages without the script instead of failing. |
| `--elide-lines <count>` | With `--filter`, shows only the last lines of each script's output. The default, 0, shows every line. |
| `--silent` | Doesn't print each command before it runs. |
| `--shell <system or bun>` | The shell the scripts run in. |
| `--jsn` | Runs packages' commands with jsn where they ask for `node`. |

`--parallel` and `--sequential` take several script names, and names with a `*`:

```sh
jsn run --parallel dev:api dev:web
jsn run --parallel --filter '*' 'build:*'
```

## Moving from Bun

The options and patterns are the ones `bun run` takes, so `bun run` in a script becomes `jsn run`. The differences:

- jsn takes `--watch` after the file too, not only before it.
- `--bun` is `--jsn`.
- A file is run with `jsn run main.ts`, never `jsn main.ts`, because `jsn main.ts app` writes an executable.
- There is no `-e`, `-p` or `jsn run -`, which take a program as text, and no `--hot`.
- Packages are not installed while a program runs. A missing one is an error that gives the `jsn add` command to run.
