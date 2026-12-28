# The package manager

jsn installs packages from the npm registry and manages repositories that hold several packages. It is Bun's package manager with `jsn` in place of `bun`: the same commands, the same options and the same lockfile, so a project can move from Bun, or use both, with no change.

```sh
jsn install              # install what package.json asks for
jsn add zod              # add a package
jsn add --dev typescript # add a package only development needs
jsn remove zod
```

## Commands

| Command | What it does |
| --- | --- |
| `jsn install`, `jsn i` | Installs every package `package.json` asks for, and writes `bun.lock`. |
| `jsn ci` | Installs exactly what `bun.lock` holds, and fails when `package.json` disagrees with it. Use it in CI. It is `jsn install --frozen-lockfile`. |
| `jsn add <package>` | Adds a package to `package.json` and installs it. `zod@3.20.0`, `zod@^3` and `zod@latest` pick a version. |
| `jsn remove <package>`, `jsn rm` | Removes a package. |
| `jsn update [<package>]` | Updates one package, or all, to the newest versions that `package.json`'s ranges allow. `--latest` goes past the ranges. |
| `jsn outdated` | Lists the packages that have a newer version. |
| `jsn why <package>` | Shows which packages brought a package in. |
| `jsn info <package>` | Shows a package's versions, dependencies and other details from the registry. |
| `jsn audit` | Lists installed packages with known security problems. `jsn audit fix` updates them within their ranges. |
| `jsn dedupe` | Takes out versions that another installed version can stand in for. |
| `jsn prune` | Deletes what is in `node_modules` and not in `bun.lock`. |
| `jsn link`, `jsn unlink` | Uses a package from a local folder in another project. |
| `jsn patch <package>` | Prepares a package for a change. `jsn patch --commit <package>` keeps the change as a file that every install applies. |
| `jsn publish` | Publishes the package to the registry. |
| `jsn pm <command>` | The smaller tools: `pack`, `ls`, `cache`, `version`, `licenses`, `trust`, `untrusted`, `migrate`, `bin` and `whoami`. |
| `jsn x <package> [<argument>...]` | Runs a command from a package, and fetches the package first if it isn't installed: `jsn x cowsay hello`. |

These options work with `install`, `add`, `remove` and `update`:

| Option | What it does |
| --- | --- |
| `--dev`, `--optional`, `--peer` | With `add`, the group of `package.json` the package goes in. |
| `--exact` | With `add`, writes the exact version instead of a range. |
| `--global`, `-g` | Installs for the user, not the project. |
| `--production` | Leaves out `devDependencies`. |
| `--omit <dev, optional or peer>` | Leaves out one group. |
| `--frozen-lockfile` | Fails instead of changing `bun.lock`. |
| `--lockfile-only` | Writes `bun.lock` and installs nothing. |
| `--dry-run` | Shows what would change. |
| `--filter <pattern>` | Acts on the packages of a workspace that a pattern selects. |

## Where packages come from

`package.json` names each dependency the way npm does: a version range, a tag, a Git repository, a tarball's address, or a folder with `file:` or `link:`. Registries, scopes and access tokens are read from `.npmrc`, as npm reads them.

Each version of a package is downloaded once and kept in `~/.jsn/install/cache`. An install links or copies it from there into `node_modules`, where jsn, Node.js and every other tool find it.

## The lockfile

`bun.lock` records the exact version of every package, so that everyone who installs the project gets the same ones. Commit it. It is Bun's format, a text file that shows readable changes in a diff.

A project that has a `package-lock.json`, `yarn.lock` or `pnpm-lock.yaml` and no `bun.lock` keeps its versions: the first `jsn install` converts the file.

## Install scripts

A package's own scripts, such as `postinstall`, run only when `package.json` trusts the package, because such a script can do anything to the machine it runs on:

```json
{
  "trustedDependencies": ["esbuild"]
}
```

`jsn pm untrusted` lists the packages whose scripts didn't run, and `jsn pm trust <package>` runs them and adds the package to the list. The project's own scripts always run.

## Workspaces

A workspace is one repository with several packages:

```
shop/
├── package.json
├── bun.lock
└── packages/
    ├── api/package.json
    ├── ui/package.json
    └── web/package.json
```

The `package.json` at the root lists the folders, with `*` and `**`, and `!` to leave some out:

```json
{
  "name": "shop",
  "workspaces": ["packages/*"]
}
```

A package uses another by its name, with `workspace:*` as the version:

```json
{
  "name": "web",
  "dependencies": {
    "ui": "workspace:*"
  }
}
```

```ts
import { Button } from "ui";
```

- One `jsn install`, from any folder of the workspace, installs all the packages, and there is one `bun.lock`.
- The import above gives the files in `packages/ui`, so a change there is seen at once.
- `jsn publish` writes the real version in place of `workspace:*`.

### Shared versions

A catalog gives a version once for the whole workspace. The root holds it, and a package asks for it with `catalog:`:

```json
{
  "workspaces": {
    "packages": ["packages/*"],
    "catalog": { "react": "^19.0.0" }
  }
}
```

```json
{
  "name": "web",
  "dependencies": { "react": "catalog:" }
}
```

### Some of the packages

`--filter` picks packages by name, folder or dependency. [run.md](run.md#several-packages-at-once) lists the patterns, which are the same everywhere:

```sh
jsn install --filter 'web...'
jsn add zod --filter api
jsn outdated --filter './packages/*'
jsn run --filter '*' build
```

## What packages can't do

A package that needs a native addon, a `.node` file, installs, but a program can't load the addon, as [scope.md](scope.md#skipped-on-purpose) explains. The same goes for a package that makes code from text while it runs.
