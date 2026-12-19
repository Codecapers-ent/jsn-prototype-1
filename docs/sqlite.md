# SQLite: node:sqlite

jsn gives node's `node:sqlite` module, implemented in Zig in the runtime with no embedded JavaScript and no linked SQLite library. [node-modules.md](node-modules.md) explains how built-in modules work.

## What it gives

- `DatabaseSync` (also exported as `Database`, the same class) over a file path, a `Uint8Array` of path bytes, a file URL, `":memory:"` or `""` for a temporary database, with node's options: `open`, `readOnly`, `enableForeignKeyConstraints`, `enableDoubleQuotedStringLiterals`, `allowExtension`, `timeout` and `readBigInts`, read and checked in node's order with node's errors. `open`, `close`, `isOpen`, `isTransaction`, `limits`, `location`, `prepare` and `exec` behave as node's do, including the `ERR_INVALID_STATE` errors for a database that is not open.
- `StatementSync` (also `Statement`) from `prepare`, with `run`, `get`, `all` and `iterate` over positional parameters and named parameter objects, bare or prefixed, `columns`, `sourceSQL`, `expandedSQL`, `setReadBigInts`, `setReturnArrays`, `setAllowBareNamedParameters`, `setAllowUnknownNamedParameters`, `stat`, `resetStats` and `close`. Rows are null-prototype objects, blobs are `Uint8Array`s, and an integer past the safe range is the `ERR_OUT_OF_RANGE` error node gives unless `readBigInts` is on.
- User functions and aggregates through `function` and `aggregate`, with the `varargs`, `deterministic`, `directOnly` and `useBigIntArguments` options checked as node checks them. An aggregate accumulator can be any JavaScript value. An error a callback throws reaches the program unchanged.
- Sessions through `createSession`, with `changeset`, `patchset` and `close`, and `applyChangeset` with its `filter` and `onConflict` options and node's conflict kinds and answers. Changesets and patchsets use the SQLite session format, so a changeset from node applies here and one from here applies in node for the tables both record.
- `serialize` and `deserialize` over genuine SQLite file images, `backup` giving a promise for the page count with node's `rate` and `progress` options, `createTagStore` with its `get`, `all`, `iterate`, `run` and `clear` template forms, `setAuthorizer`, `enableLoadExtension`, `enableDefensive`, `loadExtension` and `createModule` with node's checks, and the `constants` object with node's 45 entries in node's order.
- Errors in node's forms: `ERR_SQLITE_ERROR` with `errcode` and `errstr`, and the argument validation errors with node's messages.

```mermaid
flowchart LR
    program[/"import { DatabaseSync } from 'node:sqlite'"/] --> module["node-sqlite.zig<br/>the JavaScript surface, files, sessions"]
    module --> core["node-sqlite-core.zig<br/>SQL engine and file format"]
    module --> platform["platform.zig<br/>file reading and writing"]
    core --> image[("SQLite file image")]
    module --> image
```

## How it works

The module surface is `src/runtime/builtins/node-sqlite.zig`. Each class is a native constructor of length zero whose prototype holds enumerable methods of length zero, as node's C++ classes do. An instance's state is a holder record in a `WeakMap` only the module reaches; the record holds the JavaScript values (the authorizer, the statement holders, the callbacks) so the garbage collector traces them, and a native struct beside it holds the core pointer and the settings JavaScript cannot hold.

The engine is `src/runtime/builtins/node-sqlite-core.zig`, which imports only the standard library. It holds tables in memory, parses and runs SQL, and reads and writes genuine SQLite file images for `serialize`, `deserialize` and the file of a file database.

File persistence belongs to the module layer. Opening a file database reads the file image into the core, creating the file when a writable database names a new one and refusing a missing file for a read-only one. After `exec`, a statement run, `deserialize` or `applyChangeset` changes the database outside a transaction, the layer writes the serialized image back over the file and clears the core's dirty flag. A change inside a transaction reaches the file when the transaction commits. The write is one pass over the old file rather than a write to a temporary file renamed into place, so a failure part way through leaves a partial image where node's journal would leave the old database.

A session is a snapshot: `createSession` reads every table with a primary key (or the one table named) through the core, and `changeset` and `patchset` compare the tables as they stand with the snapshot, matching rows by primary key, and encode the difference in the SQLite session format. `applyChangeset` reads that format, checks each record against the table it names, asks `onConflict` where they disagree, and runs the whole application under a savepoint so an abort leaves the database as it was.

`backup` checks its arguments synchronously, as node does, then writes the serialized image to the target file as a microtask, a `rate` of pages at a time, calling `progress` with the pages remaining after each part but the last.

The `limits` object is a Proxy over the limit values, so an assignment to a known limit is checked as node checks it while the properties keep node's descriptors.

## What differs from node

- `loadExtension` refuses with `ERR_NOT_IMPLEMENTED` once node's checks pass, since jsn loads no native code into a program. `enableLoadExtension` keeps node's refusal when the database was created without `allowExtension`.
- `createModule` checks its name and options as node does, then refuses with `ERR_NOT_IMPLEMENTED`, since the core has no virtual table module registration. `CREATE VIRTUAL TABLE` is the core's to refuse.
- The authorizer is reported from the SQL text and the result columns at `prepare` and `exec` time, since the core offers no authorizer callback during prepare. The action and table of the statement, a `SQLITE_READ` per result column and the schema reads and writes around a `CREATE` or `DROP` are reported in node's order; node's fuller sequence (the reads inside expressions, the internal cascade of an `ALTER TABLE`) is not. `SQLITE_DENY` refuses the statement with node's error. `SQLITE_IGNORE` is let through, where node blanks the column or skips the write.
- The `deterministic` and `directOnly` function options and an aggregate's `inverse` are checked and recorded, and the core does not act on them: a `directOnly` function can be used in a view, and a window use of an aggregate with an `inverse` is the core's to refuse rather than a sliding window.
- `enableDoubleQuotedStringLiterals` is checked and recorded and does not change how the core reads a double-quoted name. `enableDefensive` likewise records its setting. The `timeout` option is checked and kept; one connection over an in-memory image never waits on a lock.
- The `limits` values are reported and assignments checked as node's are, and do not change what the core accepts.
- The `stat` counters count what this layer steps: `run`, `vmStep` and `fullscanStep` rise with executions and rows, and `sort`, `autoindex`, `reprepare`, `filterHit` and `filterMiss` stay at zero. Node's counters come from the SQLite virtual machine and differ in value.
- A session records changes by comparing snapshots, so the order of records in a changeset is table and row order rather than the order the changes were made, a table dropped during the session records no change, and a change to a table without a primary key records no change, as node's session records none there either. Applying a changeset is equivalent; the bytes can differ from node's for the same changes.
- The tag store cache is keyed by the SQL text rather than by the template literal itself, so two template literals with the same text share one cached statement and `size` can be smaller than node's.
- A database file is held as an image in memory and written back whole, so two connections to one file do not see each other's changes until one reopens, and there is no write-ahead log. Opening a file that is not a database fails at open with the `ERR_SQLITE_ERROR` node gives at the first query.
- `backup` writes the image from the one connection rather than copying page by page from a live database, so a change made while the promise is pending is not in the backup.
- The core has no triggers, JSON functions or window functions: `CREATE TRIGGER` fails with "triggers are not supported", and a `json_*` function is "no such function". It does give SQLite's math functions, the `median` and `percentile` aggregates and `ORDER BY` inside an aggregate call, as the SQLite inside node does. An `UPDATE` takes a row value assignment with a list of values, `SET (a, b) = (x, y)`, and refuses one whose values come from a subquery, `SET (a, b) = (SELECT ...)`, as a misused row value.
