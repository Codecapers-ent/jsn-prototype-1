# install-bun.sh

Fetches the Bun release that [check-compat-bun.sh](check-compat-bun.md) takes as its reference into a directory: the `bun` executable and its type definitions. The version is pinned to 1.4.5, and each package is checked by the SHA-512 npm's registry gives for it, so every run compares with the same Bun.

```sh
scripts/install-bun.sh
scripts/install-bun.sh /tmp/bun
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<directory>` | No | The directory to put `bun` and `bun-types/` in. The default is `tmp/bun` in the repository, which git ignores and where `check-compat-bun.sh` looks for them. |

It fetches the packages from npm's registry with `curl` and unpacks them, and runs none of their scripts. A `bun` on the PATH that is already the pinned version is linked instead of fetched, and what an earlier run fetched is kept. It knows the packages for Linux and macOS on x86_64 and aarch64 and for Windows on x86_64, where it copies `bun.exe` beside the folder as `bun.exe`, which Git Bash runs as `bun`. It needs `curl`, `tar`, `base64` and `sha512sum`, which on macOS comes with `brew install coreutils`, and exits with code 1 and a `FAIL` line when one is missing, a package does not match its SHA-512 or the platform has no package.

To move to another release, change `bun_version` and the five SHA-512 values, as the comment beside them says, run `check-compat-bun.sh`, and update the version in [bun.md](../docs/bun.md), [CLAUDE.md](../CLAUDE.md) and `AGENTS.md`.
