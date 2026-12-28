# Configuration

jsn needs none. Every command works in a folder that holds only source files:

```sh
jsn run main.ts
jsn test
jsn fmt
```

TypeScript, JSX, ES modules and CommonJS, tests, formatting and imports of data files all work without a setting, and jsn has no config file of its own.

## Files jsn reads when they are there

| File | What jsn takes from it |
| --- | --- |
| `package.json` | The packages, the scripts, the workspaces, and `"type"`, `"exports"` and `"imports"`, as [module-formats.md](module-formats.md) explains. |
| `bun.lock` | The exact version of each package. |
| `bunfig.toml` | The settings below. |
| `.npmrc` | Registries and access tokens. |
| `.prettierrc` and Prettier's other config files, `.editorconfig` | How [`jsn fmt`](formatter.md#settings) formats. |
| `.gitignore`, `.prettierignore` | What `jsn fmt` passes over. |

jsn doesn't need a `tsconfig.json` and doesn't read one. An editor may want one for checking types.

## bunfig.toml

A project that wants something other than the defaults, and doesn't want to repeat an option, can put it in `bunfig.toml`, Bun's settings file. A project that comes from Bun keeps the one it has.

```toml
[run]
shell = "system"

[install]
exact = true

[test]
retry = 2
preload = ["./test/setup.ts"]
coverageThreshold = 0.9

[fmt]
printWidth = 100
singleQuote = true
```

jsn reads `[run]`, `[install]`, `[test]` and `[fmt]`, and passes over the rest.

## Which setting wins

1. an option on the command line;
2. an environment variable;
3. the project's files;
4. the user's own `~/.bunfig.toml` and `~/.npmrc`;
5. the default.

## Environment variables

| Variable | What it does |
| --- | --- |
| `NO_COLOR` | Turns colours off in every command's output. |
| `JSN_FULL_STACK` | Lists every call in an uncaught error's [call stack](errors.md#errors-while-a-program-runs). |
| `CI` | Makes `jsn test` fail on a missing snapshot instead of saving it. |

`--env-file <file>` with `jsn run` or `jsn test` sets variables for the program from a file.
