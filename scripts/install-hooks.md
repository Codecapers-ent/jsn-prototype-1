# install-hooks.sh

Enables the checked-in [pre-commit hook](../.githooks/pre-commit) in this clone: it links `.githooks/pre-commit` into the clone's git hooks directory, which the clone's worktrees share. It changes no git configuration. Run it once in each clone.

```sh
scripts/install-hooks.sh
```

It takes no arguments and needs `git`. From then on every `git commit` runs [test-everything.sh](test-everything.md) first, which runs the build and test targets whose files changed, and the commit is refused when one fails. [docs/what-changed.md](../docs/what-changed.md) explains the set-up.
