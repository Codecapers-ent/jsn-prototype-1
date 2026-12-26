# test-self-contained-compiler.sh

A smoke test of CLAUDE.md's rule that jsn is one self-contained file. It copies the jsn compiler alone into folders that hold nothing else and checks that each copy compiles a program with no other file beside it.

```sh
scripts/test-self-contained-compiler.sh
```

With no argument it tests the jsn on the `PATH`, the one a person runs. To test a compiler just built, give its path:

```sh
zig build
scripts/test-self-contained-compiler.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | No | The path of the jsn compiler to test. Without it, the test uses the jsn on the `PATH`, and fails saying so when there is none. |

It follows the compiler through any symbolic links to the file itself, so a `jsn` on the `PATH` that links to `zig-out/bin/jsn` tests that file, and prints the path of the file it tests.

It needs nothing but the compiler: not node, not TypeScript and no file of the repository's but the script. It writes a TypeScript hello world, `hello.ts`, and checks three copies of the compiler:

- jsn copied alone into an empty folder;
- jsn copied into a `bin` folder with an empty `lib` folder beside it, as a compiler installed in `~/.local/bin` has `~/.local/lib` beside it;
- a folder holding only a symbolic link to the copy in the empty folder.

For each copy, it compiles `hello.ts` and checks that the executable prints `Hello, world!` and a line feed on standard output, writes nothing on standard error and exits with code 0. It then compiles `hello.ts` with `--target` for every target and checks that each executable's header names the file format and processor of its target. Every compile and run is from a working directory away from the copy.

It works in its own temporary directory under `tmp/` and removes it when it ends. It exits with code 0 and prints `PASS` when every check passes, and exits with code 1 and prints `FAIL` for each check that failed, with what the compiler printed, otherwise.
