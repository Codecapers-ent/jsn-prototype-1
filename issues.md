# Known faults

Every fault known in jsn's existing code, first gathered from the docs, the audits, the comments in the source and CI. A fault is existing jsn code that crashes, hangs, loses data or gives a wrong result, as [CLAUDE.md](CLAUDE.md#what-a-fault-is) has it. Each is here once, with a link to where it was found.

The list was made by reading, not by running programs. A line says "not confirmed" where reading could not show whether the fault is still there.

These are not faults in existing code, so they are not on the list:

- What node or TypeScript supports or does and jsn doesn't yet, options that jsn ignores included, which [compatibility.md](compatibility.md) lists.
- What jsn leaves out on purpose or has put off, which [skipped.md](skipped.md) lists with the reasons, and the planned features in [future-features.md](docs/future-features.md).
- Features jsn doesn't have yet. [scope.md](docs/scope.md), [HANDOVER.md](docs/HANDOVER.md) and each module's own doc say what is missing.
- Code that works but is not a port of its original, which [faithful-port-audit.md](docs/faithful-port-audit.md) lists.
- Checks that don't run in CI, which [remaining-work.md](docs/remaining-work.md#checks-off-in-ci-on-windows-and-the-macs) lists, and the hardening in [TODO.md](TODO.md) and [security.md](docs/security.md).
- Code that is to be replaced: jsn's SQL engine by the real SQLite, and its DNS client by a port of c-ares. [sqlite.md](docs/sqlite.md#what-differs-from-node) and [dns.md](docs/dns.md#where-jsn-differs-from-node) list what they get wrong.
- Bun's standard library, and the npm packages still to be tested.
- Wrong comments and asserts.

## Faults

None are known.
