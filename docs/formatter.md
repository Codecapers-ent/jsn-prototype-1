# The code formatter: jsn fmt

`jsn fmt` puts a project's files in one consistent style. Its output is [Prettier](https://prettier.io)'s, and its options are those of Bun's `bun fmt`. There is nothing to install or set up.

```sh
jsn fmt                      # this folder and everything below it
jsn fmt src "test/**/*.ts"   # these files and folders
```

It rewrites the files that need it, prints their names, and leaves the others alone:

```
src/cart.ts
src/main.ts
Formatted 2 files, 14 unchanged
```

It formats JavaScript, TypeScript, JSX, JSON, CSS, SCSS, Less, HTML, Vue, Svelte, Markdown, YAML, TOML and GraphQL. It passes over `node_modules`, lockfiles, minified files and whatever `.gitignore` names.

## In CI

```sh
jsn fmt --check
```

`--check` changes nothing and lists the files that need formatting.

| Exit code | Meaning |
| --- | --- |
| 0 | Every file is formatted. |
| 1 | With `--check`, a file needs formatting. |
| 2 | A file couldn't be read or has a syntax error. |

## Before a commit

```sh
jsn fmt --staged
```

`--staged` formats the files staged in Git and stages the result. A file that also has changes that aren't staged is only checked, since staging it again would commit the rest of the changes too.

## Options

| Option | What it does |
| --- | --- |
| `--check`, `-c` | Writes nothing, and fails when a file needs formatting. |
| `--list-different`, `-l` | Like `--check`, but prints only the file names. |
| `--staged` | Formats the files staged in Git. |
| `--changed[=<ref>]` | Formats the files that differ from a Git ref, or from the default branch. |
| `--stdin-filepath <path>` | Formats standard input as if it were that file, and prints it. Editors use this. |
| `--ignore-pattern <glob>` | Passes over the files that match. Can be repeated. |
| `--print-width <columns>` | Where long lines are wrapped. The default is 80. |
| `--tab-width <spaces>` | Spaces for each level of indentation. The default is 2. |
| `--use-tabs` | Indents with tabs. |
| `--no-semi` | Writes semicolons only where they are needed. |
| `--single-quote` | Uses single quotes. |
| `--trailing-comma <all, es5 or none>` | Where trailing commas go. The default is `all`. |
| `--sort-imports` | Sorts and groups the imports. |

Prettier's other options work too, under the same names.

## Settings

With no settings, `jsn fmt` uses Prettier's defaults. A project that wants something else can say so where it already does:

- a Prettier config, such as `.prettierrc`, and `.prettierignore`;
- `.editorconfig`, for indentation, line length and line endings;
- `[fmt]` in `bunfig.toml`, which wins over both.

An option on the command line wins over them all. `// prettier-ignore` keeps the next statement as it is.

`jsn fmt` is always the formatter. A script named `fmt` in `package.json` runs with `jsn run fmt`.
