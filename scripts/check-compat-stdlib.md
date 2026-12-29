# check-compat-stdlib.sh

Checks how much of the JavaScript standard library jsn gives, and writes the result as a collapsible checklist. Where [check-compat-esm.sh](check-compat-esm.md) tests how features behave, this check lists every built-in by name, so a missing method, or one defined with the wrong name, length or attributes, shows as its own line. A failed check never fails the script. Each Linux [test workflow](../docs/workflows/test-compiler.md) runs it, in the Compatibility job on Linux, and only there while it is off on Windows and the Macs for now ([test-compiler.md](../docs/workflows/test-compiler.md)), after the ESM check, and shows the checklist on the run page.

```sh
zig build
scripts/check-compat-stdlib.sh zig-out/bin/jsn tmp/compat-stdlib
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to check. |
| `<result-directory>` | Yes | The directory to write the results to. It is made if it does not exist, and the data it downloads is kept in it between runs. |

| Variable | Default | What it does |
| --- | --- | --- |
| `BCD_VERSION` | `8.1.13` | The version of MDN's browser compatibility data to take the built-ins from. A newer version can add or change entries, so it is pinned. |
| `BCD_SHA256` | `de2b65fd…3a446b` | The SHA-256 of that version's npm package, which the download must match. Change it with `BCD_VERSION`. |
| `COMPAT_TIMEOUT` | `10` | The seconds each compile and each run may take. A program that takes longer fails, though the checks it printed before it stopped still count. |

The checks are every built-in object, constructor, function, method and property that [MDN's browser compatibility data](https://github.com/mdn/browser-compat-data), the data behind MDN's JavaScript reference, lists under `javascript.builtins` and marks as on the standards track: ECMAScript's built-ins, such as `Array`, `Map` or `Atomics`, and ECMA-402's `Intl`. It downloads the data's npm package from the npm registry, checks its SHA-256, and reads its `data.json` as JSON. Entries that name a behaviour rather than a property, in snake case such as `constructor_without_parameters`, are left out.

Each built-in is one category, such as `Array` or `Intl.Collator`, with the global functions and values, such as `parseInt` and `NaN`, in a category of their own. Its program looks up each member where the specification puts it, as the anchor of the member's specification link says: on the constructor, such as `Array.from`, or on its prototype, such as `Array.prototype.at`. Built-ins that are not global, such as `TypedArray` or `GeneratorFunction`, are reached from the objects that have them. For each member it prints what it finds from the property's descriptor, without calling a getter: a function with its `name` and `length`, `accessor` with `get` and `set` for the functions it has, the type of any other data property's value, or `missing`, followed by the property's attributes, `w`, `e` and `c` for writable, enumerable and configurable, or `-` for each it lacks. The built-in itself, such as `Array` on the global object, prints only what it is. So the check measures how each member is defined, as the specification lays it out, and not what it does: a method that exists with the right name, length and attributes passes even when it returns the wrong result. [check-conformance.sh](check-conformance.md) measures what the built-ins do. Before December 2026 it printed only `function`, `accessor` or the type, so a method with the wrong `length` or a property with the wrong attributes still passed.

node v26 runs each program first, and a member node does not have, such as one of a proposal node does not ship yet, or an instance property no constructor or prototype has, is left out and counted in the description. A check passes when jsn's executable prints the same as node for that member. It writes the checklist with [compat-lib.sh](compat-lib.md), with the same parts as the other checklists, and prints each failed check with its reason first. It writes these files to the result directory:

| File | What it holds |
| --- | --- |
| `results.tsv` | One line for each check: the job, the check's place in the job, jsn's result, `REF` for node as the reference, the category, the name and the reason a check failed, separated by tabs. |
| `results.tsv.md` | The checklist, as Markdown. |
| `jobs.tsv` | The programs run, one per line. |
| `programs/` | The program for each built-in, with node's output and the results jsn must match. |

It exits with code 0 once the checklist is written, whatever the checks give, and with code 1 when it cannot run them: node v26, `curl`, `tar`, `sha256sum` and `timeout` must be on the PATH, and the npm registry must be reachable unless the result directory already has the data.
