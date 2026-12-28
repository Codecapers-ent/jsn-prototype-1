# The test runner: jsn test

`jsn test` finds a project's tests, compiles them and runs them in parallel. Tests written for Jest, Vitest, Mocha, Bun or `node:test` run as they are.

```ts
// cart.test.ts
import { totalPrice } from "./cart.ts";

test("adds the prices", () => {
  expect(totalPrice([{ price: 2 }, { price: 3 }])).toBe(5);
});
```

```sh
jsn test
```

`test` and `expect` are there without an import. This doc covers the command and mocking. [test.md](test.md) explains the `node:test` module, which also works in any program with no test runner.

## Which tests run

`jsn test` looks in the current folder and below for files named `*.test.*`, `*_test.*`, `*.spec.*` and `*_spec.*`, with the ending of a JavaScript or TypeScript file. It passes over `node_modules` and folders whose name starts with a dot.

```sh
jsn test cart checkout          # the files whose path has "cart" or "checkout" in it
jsn test ./test/cart.test.ts    # this file
jsn test -t "adds the prices"   # the tests whose name matches
```

The name that `-t` matches is the test's own, after the names of the `describe` blocks around it.

## Tests written for other runners

A test keeps its imports. Under `jsn test`, `vitest`, `@jest/globals`, `mocha` and `bun:test` all give jsn's runner, whether or not the package is installed.

| Written for | What works |
| --- | --- |
| Jest | `describe`, `test`, `it`, `beforeAll`, `beforeEach`, `afterEach`, `afterAll` and `expect` as globals or from `@jest/globals`; `test.each`, `test.only`, `test.skip`, `test.todo` and `test.failing`; `jest.fn`, `jest.spyOn`, `jest.mock`; fake timers; snapshots. |
| Vitest | The same from `vitest`, with `vi` in place of `jest`, `vi.hoisted`, `test.concurrent` and `expectTypeOf`. |
| Bun | Everything in `bun:test`. |
| Mocha | `describe` and `it`, `context` and `specify`, `before` and `after`, the `suite`, `test`, `setup` and `teardown` style, `this.timeout()`, `this.skip()` and `done` callbacks. Chai, `node:assert` and other assertion packages work as in any program. |
| Node.js | `node:test`, with its results in the same report. |

One project can mix them. jsn doesn't read `jest.config.js` or `vitest.config.ts`: most of what they set, such as how to compile TypeScript, isn't needed. What is needed goes in an option or in [`bunfig.toml`](configuration.md).

## Tests run in parallel

jsn runs as many test files at once as the machine has processor cores. Each file runs in a process of its own, with its own globals, modules and mocks, so files can't affect each other, and a file that crashes fails alone.

```mermaid
flowchart LR
    jsn["jsn test<br>finds the files, compiles them,<br>prints the results"] --> w1["cart.test.ts"]
    jsn --> w2["checkout.test.ts"]
    jsn --> w3["login.test.ts"]
    w1 --> report["One report,<br>one exit code"]
    w2 --> report
    w3 --> report
```

- `--parallel=4` runs four files at once, and `--parallel=1` one after another.
- The output of each file is printed together, never mixed with another's.
- `JEST_WORKER_ID` holds a number from 1 up that is different in each file running at that moment, for tests that need a database or a port of their own.

Inside a file, tests run in order. Tests that spend their time waiting can overlap: `test.concurrent` marks one, and `--concurrent` marks them all, with `test.serial` for the exceptions.

`--shard=1/3` runs the first third of the files, to split a large suite over three machines.

## Mocking modules

A test can put its own version in place of any module: a file of the project, a package or a `node:` module. The test gets the mock, and so does everything it imports.

### In code

```ts
import { sendEmail } from "./email.ts";
import { signUp } from "./sign-up.ts";

jest.mock("./email.ts", () => ({ sendEmail: jest.fn() }));

test("sends a welcome email", async () => {
  await signUp("sam@example.com");
  expect(sendEmail).toHaveBeenCalledWith("sam@example.com", "Welcome");
});
```

`jest.mock` takes the module and a function that returns its exports. It runs before the file's imports, wherever it is written, so the real module never runs.

| Call | What it does |
| --- | --- |
| `jest.mock(path, factory)`, `vi.mock` | Replaces a module with what `factory` returns. |
| `jest.mock(path)`, `vi.mock` | Uses the module's file in `__mocks__`, or makes a mock when there is none. |
| `jest.unmock(path)`, `vi.unmock` | Gives the real module after all. |
| `jest.requireActual(path)`, `await vi.importActual(path)` | Gives the real module, so that a mock can keep part of it. |
| `mock.module(path, factory)` | Bun's form. It takes effect when the call runs, and modules imported before see the new exports from then on. |

To replace one function and keep the rest:

```ts
jest.mock("./prices.ts", () => ({
  ...jest.requireActual("./prices.ts"),
  currentRate: () => 1.5,
}));
```

### In a __mocks__ folder

A mock that several tests use goes in a file of its own:

```
shop/
├── __mocks__/
│   └── stripe.ts           the mock of the package stripe
├── node_modules/
└── src/
    ├── __mocks__/
    │   └── email.ts        the mock of src/email.ts
    ├── email.ts
    └── sign-up.ts
```

- **For a file of the project**, the `__mocks__` folder is beside the file, and a test turns the mock on with `jest.mock("./email.ts")`.
- **For a package**, the `__mocks__` folder is beside `node_modules`, and every test gets the mock without asking. A package with a scope has a folder: `__mocks__/@acme/log.ts`.
- **For a `node:` module**, the file is beside `node_modules` too, as `__mocks__/fs.ts`, and a test turns it on with `jest.mock("node:fs")`.

### Automatic mocks

`jest.mock("./email.ts")` with no function and no file in `__mocks__` makes the mock from the module itself. Each function becomes a mock function that returns `undefined`, each class a class whose methods are mock functions, each object an object of the same shape, and each array an empty one. Numbers, strings and other plain values stay as they are.

### Mock functions

`jest.fn()`, `vi.fn()` and `mock()` make a function that records its calls, and `spyOn(object, "method")` does the same for a method that is already there. Each has `mockReturnValue`, `mockResolvedValue`, `mockImplementation`, their `Once` forms, and the matchers `toHaveBeenCalled`, `toHaveBeenCalledTimes` and `toHaveBeenCalledWith`.

`jest.restoreAllMocks()` puts back what `spyOn` replaced. Module mocks end with the test file, so they need no cleaning up.

## Snapshots

`expect(value).toMatchSnapshot()` compares a value with the one saved in the `__snapshots__` folder beside the test, and saves it the first time. `toMatchInlineSnapshot()` keeps it in the test file. After a change that is meant, `jsn test -u` writes them again. When `CI` is set in the environment, a missing snapshot fails the test instead of being saved.

## Watch mode

```sh
jsn test --watch
```

jsn runs the tests, then waits. When a file changes, it runs the test files that use it, directly or through other files.

## Coverage

```sh
jsn test --coverage
```

The report shows how much of each file the tests ran, and which lines they missed. `--coverage-reporter=lcov` writes it to a file in `coverage`, or in the folder that `--coverage-dir` names.

## Options

| Option | What it does |
| --- | --- |
| `--test-name-pattern <regex>`, `-t` | Runs only the tests whose full name matches. |
| `--parallel=<count>` | How many files run at once. The default is the number of processor cores. |
| `--concurrent` | Treats every test as `test.concurrent`. |
| `--max-concurrency <count>` | How many concurrent tests of a file run at once. The default is 20. |
| `--watch` | Runs the tests a change affects each time a file changes. |
| `--timeout <ms>` | How long each test may take. The default is 5000. |
| `--bail[=<count>]` | Starts no more tests after that many failures, or after one. |
| `--retry <count>` | Runs a failed test again, up to that many times. |
| `--rerun-each <count>` | Runs each file that many times, to find tests that fail now and then. |
| `--randomize`, `--seed <number>` | Runs the tests in a random order. The seed it prints gives the same order again. |
| `--todo` | Runs the tests marked `test.todo` too. |
| `--update-snapshots`, `-u` | Writes the snapshots again. |
| `--coverage`, `--coverage-reporter <text or lcov>`, `--coverage-dir <folder>` | Reports what the tests ran. |
| `--reporter <junit or dots>`, `--reporter-outfile <file>` | Another form of report. `junit` needs a file. |
| `--shard=<index>/<count>` | Runs one part of the test files. |
| `--preload <file>` | Runs a file before each test file. |

`jsn test` exits with code 0 when every test passed, and 1 when one failed, when a file didn't compile or when it found no tests. It is always the test runner: a script named `test` in `package.json` runs with `jsn run test`.
