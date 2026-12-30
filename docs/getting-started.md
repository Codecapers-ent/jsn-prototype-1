# Getting started with jsn

jsn runs JavaScript and TypeScript, and compiles them to native executables: one file that runs on its own, with no Node.js, no `node_modules` folder and nothing else to install beside it. The package manager, the test runner and the code formatter are built in.

This guide takes you from nothing to a small program that you have run, tested and built. You need a terminal and a little JavaScript. If you already use another tool, there is a guide that starts from what you know:

- [Getting started for Node.js users](getting-started-node.md)
- [Getting started for Bun users](getting-started-bun.md)
- [Getting started for web developers](getting-started-web.md)
- [Getting started for TypeScript developers](getting-started-typescript.md)

## Get jsn

jsn runs on Linux and macOS, on x86_64 and 64-bit Arm, and on Windows on x86_64. You build it from source, which needs [Git](https://git-scm.com) and [Zig](https://ziglang.org/download/) 0.16.0:

```sh
git clone https://github.com/codecapers-ent/jsn-prototype-1.git
cd jsn-prototype-1
zig build
```

The compiler is now `zig-out/bin/jsn`, or `zig-out\bin\jsn.exe` on Windows. It is one file that needs nothing beside it, so to install it, copy it to a folder on your `PATH`:

```sh
mkdir -p ~/.local/bin
cp zig-out/bin/jsn ~/.local/bin/jsn
```

## Run a program

Make a folder for your program, and in it a file named `hello.ts`:

```ts
console.log("Hello, world!");
```

Run it:

```sh
jsn run hello.ts
```

```
Hello, world!
```

There is nothing to set up first: no config file and no build step. `jsn run` takes `.js` files the same way.

## Write something useful

This program finds the most common words in a text file. It is in two files, to show how one file uses another. First, `count.ts`:

```ts
export type WordCount = { word: string; count: number };

export function countWords(text: string): WordCount[] {
  const counts = new Map<string, number>();
  for (const word of text.toLowerCase().match(/\p{Letter}+/gu) ?? []) {
    counts.set(word, (counts.get(word) ?? 0) + 1);
  }
  return [...counts]
    .map(([word, count]) => ({ word, count }))
    .sort((a, b) => b.count - a.count);
}
```

Then `words.ts`, which reads the file you name and prints the top three:

```ts
import { readFileSync } from "node:fs";
import { countWords } from "./count.ts";

const file = process.argv.at(-1)!;
const text = readFileSync(file, "utf8");

for (const { word, count } of countWords(text).slice(0, 3)) {
  console.log(`${word}: ${count}`);
}
```

Two things to notice:

- An import names the file in full, `./count.ts`, with its ending.
- `node:fs` is one of Node.js's own modules. jsn has [most of them](scope.md#node-modules) built in.

Give it something to read, and run it. Whatever you write after the file's name goes to your program:

```sh
echo "The cat sat on the mat, and the dog sat on the cat." > story.txt
jsn run words.ts story.txt
```

```
the: 4
cat: 2
sat: 2
```

The files so far are in [examples/getting-started/new-users](../examples/getting-started/new-users), if you would rather copy them.

Add `--watch`, and jsn runs the program again each time you save one of its files. Press Ctrl+C to stop it.

```sh
jsn run words.ts --watch story.txt
```

## When something is wrong

jsn shows the line, says what is wrong with it and, when it can, how to fix it. Misspell `countWords` as `countWord` in the import in `words.ts`, and you get:

```
error: "./count.ts" has no export named "countWord"
  --> words.ts:2:10
   |
 2 | import { countWord } from "./count.ts";
   |          ^^^^^^^^^ not exported by "./count.ts"
   |
help: "./count.ts" exports "countWords". Did you mean that?
```

jsn does not check TypeScript's types: it takes them out and compiles what is left. Your editor shows type errors as you write, and `tsc --noEmit` checks a whole project. [errors.md](errors.md) explains the messages.

## Import a data file

The words "the" and "on" say little about a text. List the words to leave out in `ignore.yaml`:

```yaml
- the
- on
- and
```

A YAML, JSON, CSV or TOML file can be imported like any other file. Change `words.ts` to use it:

```ts
import { readFileSync } from "node:fs";
import { countWords } from "./count.ts";
import ignored from "./ignore.yaml";

const file = process.argv.at(-1)!;
const text = readFileSync(file, "utf8");
const counts = countWords(text).filter(({ word }) => !ignored.includes(word));

for (const { word, count } of counts.slice(0, 3)) {
  console.log(`${word}: ${count}`);
}
```

```sh
jsn run words.ts story.txt
```

```
cat: 2
sat: 2
mat: 1
```

[data-imports.md](data-imports.md) lists the kinds of file and what each one gives.

## Test it

Write a test in `count.test.ts`:

```ts
import { expect, test } from "vitest";
import { countWords } from "./count.ts";

test("counts words whatever their case", () => {
  expect(countWords("The cat saw the dog")[0]).toEqual({ word: "the", count: 2 });
});
```

```sh
jsn test
```

`jsn test` finds every `*.test.ts` file and runs them in parallel. You don't install Vitest: jsn's test runner understands tests written for Jest, Vitest, Bun, Mocha and Node.js. [test-runner.md](test-runner.md) has the rest, mocks and coverage included.

## Add a package

`jsn add` installs a package from [npm](https://www.npmjs.com) and records it in `package.json`, which it makes when there is none. This one colours text:

```sh
jsn add picocolors
```

Import it at the top of `words.ts`, and use it where the program prints:

```ts
import pc from "picocolors";
```

```ts
  console.log(`${pc.green(word)}: ${count}`);
```

`jsn install` installs everything `package.json` lists, which is what you run after you clone a project. [package-manager.md](package-manager.md) covers the other commands, and repositories that hold several packages.

## Format your code

```sh
jsn fmt
```

This rewrites the files in the folder in one consistent style, the same as Prettier's. [formatter.md](formatter.md) gives its options.

## Build an executable

To ship the program, name the file to start from and the executable to write:

```sh
jsn words.ts words
./words story.txt
```

On Windows, name it `words.exe` and run `.\words.exe story.txt`.

`words` holds your program, the package and the YAML data as machine code, with the parts of jsn's runtime that they use. Copy that one file to another machine and it runs there.

One machine can build for all of them. `--target` picks the platform:

```sh
jsn --target x86_64-windows words.ts words.exe
jsn --target aarch64-macos words.ts words-mac
```

The targets are `x86_64-linux`, `aarch64-linux`, `x86_64-macos`, `aarch64-macos` and `x86_64-windows`.

In an executable there is no script file in `process.argv`, so the first argument is `process.argv[1]`, where under `jsn run` it is `process.argv[2]`. That is why `words.ts` reads the last argument, `process.argv.at(-1)`. The [Node.js guide](getting-started-node.md#arguments) shows a way for programs that take several.

## What jsn doesn't do

- It runs no code made from text while a program runs, so `eval`, `new Function("...")` and WebAssembly don't work.
- It has no TLS yet, so a program can't open an `https:` address.
- It loads no native addons, the packages that hold a `.node` file.

[scope.md](scope.md) lists everything jsn does and what it leaves out, with the reasons.

## Where to go next

| To | Read |
| --- | --- |
| Run scripts from `package.json`, and see every option of `jsn run` | [run.md](run.md) |
| Use several processor cores | [threads.md](threads.md) |
| Know which settings jsn reads, all of them optional | [configuration.md](configuration.md) |
| See which Node.js modules and globals there are | [scope.md](scope.md#node-globals) |
| Read more programs | [examples/programs](../examples/programs) |
