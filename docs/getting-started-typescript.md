# Getting started for TypeScript developers

jsn runs TypeScript as it is and compiles it to a native executable. There is no JavaScript in between: no output folder, no source maps and no build step before a run.

jsn takes the types out without checking them, as Node.js and Bun do. TypeScript's own compiler, `tsc`, stays the tool that checks your types, and the last thing you need it for. This guide sets up a small project where the two work side by side. [Get jsn](getting-started.md#get-jsn) first.

## The commands you know

| With TypeScript's tools | With jsn |
| --- | --- |
| `tsx main.ts`, `ts-node main.ts` | `jsn run main.ts` |
| `tsx watch main.ts` | `jsn run main.ts --watch` |
| `tsc`, then `node dist/main.js` | `jsn run main.ts` |
| `tsc --noEmit` | The same: `tsc` checks, jsn runs. |
| `vitest`, or `jest` with `ts-jest` | `jsn test` |
| `prettier --write .` | `jsn fmt` |
| `tsc` and a bundler, to ship | `jsn main.ts app` |

## Start a project

```sh
mkdir -p invoice/src
cd invoice
jsn add --dev typescript @types/node
```

`typescript` is there to check types, and `@types/node` describes Node.js's modules to it. The program itself needs neither. Open the `package.json` that made, and add a type and a script:

```json
{
  "name": "invoice",
  "type": "module",
  "scripts": {
    "check": "tsc"
  }
}
```

Keep the `"devDependencies"` that are there. Then write `tsconfig.json`:

```json
{
  "compilerOptions": {
    "strict": true,
    "noEmit": true,
    "target": "esnext",
    "module": "nodenext",
    "allowImportingTsExtensions": true,
    "verbatimModuleSyntax": true,
    "isolatedModules": true,
    "types": ["node"]
  }
}
```

jsn doesn't read this file. It is for `tsc` and your editor, and these settings make them ask for the code jsn runs:

| Setting | Why |
| --- | --- |
| `noEmit` | `tsc` only checks. Nothing needs the JavaScript it would write. |
| `allowImportingTsExtensions` | Lets an import name a `.ts` file, which jsn needs. |
| `verbatimModuleSyntax` | Reports an import of a type that isn't marked `type`, which jsn can't take out. |
| `isolatedModules` | Reports code that can't be compiled one file at a time. |

## Write a program

`src/invoice.ts` has an enum, an interface and a class with parameter properties:

```ts
export enum Currency {
  AUD = "AUD",
  USD = "USD",
}

export interface Line {
  item: string;
  quantity: number;
  price: number;
}

export class Invoice {
  constructor(
    readonly currency: Currency,
    private readonly lines: Line[],
  ) {}

  total(): number {
    return this.lines.reduce((sum, line) => sum + line.quantity * line.price, 0);
  }

  toString(): string {
    return `${this.currency} ${this.total().toFixed(2)}`;
  }
}
```

`src/main.ts` reads the lines from a file and prints the total:

```ts
import { readFileSync } from "node:fs";
import { Currency, Invoice, type Line } from "./invoice.ts";

const lines: Line[] = JSON.parse(readFileSync("lines.json", "utf8"));
const invoice = new Invoice(Currency.AUD, lines);
console.log(String(invoice));
```

`lines.json`, beside the `src` folder:

```json
[
  { "item": "Desk", "quantity": 1, "price": 420 },
  { "item": "Lamp", "quantity": 2, "price": 35.5 }
]
```

Check it, then run it:

```sh
jsn run check
jsn run src/main.ts
```

```
AUD 491.00
```

The project so far is in [examples/getting-started/typescript](../examples/getting-started/typescript).

### Two rules for imports

Look at the second import in `main.ts`:

- **It names `./invoice.ts`,** the file that is there. `./invoice` and `./invoice.js` aren't found, because jsn, like Node.js, changes no name into another.
- **It marks `Line` as a `type`.** An interface is gone once the types are out, so an import that asks for it as a value fails. Use `import { type Line }`, or `import type { Line }` when all the names are types.

With the settings above, `tsc` and your editor report both before you run anything.

## Work on it

```sh
jsn run src/main.ts --watch
```

Because jsn doesn't check types, a type error doesn't stop the program, and you can finish a thought before you tidy it. Leave `tsc --watch` running in a second terminal, or let your editor show the errors.

Tests are TypeScript too. `src/invoice.test.ts`:

```ts
import { expect, test } from "vitest";
import { Currency, Invoice } from "./invoice.ts";

test("adds up the lines", () => {
  const lines = [{ item: "Lamp", quantity: 2, price: 35.5 }];
  expect(new Invoice(Currency.USD, lines).total()).toBe(71);
});
```

```sh
jsn test
```

jsn runs this without Vitest installed. For `tsc` to know the types of `expect` and `test`, add the package you import them from: `jsn add --dev vitest`.

In CI, run the check and the tests:

```sh
jsn ci
jsn run check
jsn test
```

## Build an executable

```sh
jsn src/main.ts invoice
./invoice
```

`invoice` runs without the source, `node_modules` or Node.js. `jsn --target aarch64-macos src/main.ts invoice-mac` builds it for another platform, one of the [targets](../README.md#platforms).

## What jsn does with TypeScript

| TypeScript | In jsn |
| --- | --- |
| Types, interfaces, generics, `as`, `satisfies`, `!`, overloads, `declare` | Taken out. They cost nothing when the program runs. |
| `enum`, `const enum`, `namespace`, parameter properties | Compiled, as `tsc` compiles them. Node.js's own TypeScript support leaves these out. |
| Decorators | ECMAScript's, the ones TypeScript has had since 5.0. [typescript-decorators.md](typescript-decorators.md) explains them. |
| `experimentalDecorators`, `emitDecoratorMetadata` | Not there. A library built on them, such as one that reads the types of a constructor's parameters, doesn't work. |
| `.tsx` files | JSX becomes calls to `React.createElement`, or to the function a `/** @jsx h */` comment names. Fragments, `<>...</>`, and the `react-jsx` setting aren't there yet. [typescript-jsx.md](typescript-jsx.md) has the details. |
| `import x = require("...")` | Not there. Write `import x from "..."`. |

## Bring a project you have

| If your project | Change |
| --- | --- |
| Writes imports as `./helper` or `./helper.js` | Name the file: `./helper.ts`. A folder's file is `./shapes/index.ts`. |
| Imports types without `type` | Turn on `verbatimModuleSyntax`, and let your editor's quick fix mark them. |
| Uses `paths`, such as `@/helper` | jsn doesn't read `tsconfig.json`. Use `"imports"` in `package.json`, which `tsc` reads too: `"#src/*": "./src/*"`, then `import { x } from "#src/helper.ts"`. |
| Uses `"module": "commonjs"` | Set `"type": "module"` in `package.json`, and keep `import` and `export`. |
| Imports YAML, CSV or other [data files](data-imports.md) | jsn needs nothing. Tell `tsc` what they are, as below. |

`tsc` doesn't know what a data file holds. A file such as `src/data.d.ts` tells it, for every file with that ending:

```ts
declare module "*.yaml" {
  const value: any;
  export default value;
}
```

[Getting started for Node.js users](getting-started-node.md#what-to-check-in-your-code) lists what else to check in a program written for Node.js.

## Where to go next

| To | Read |
| --- | --- |
| See every option of `jsn run` | [run.md](run.md) |
| Write tests and mock modules | [test-runner.md](test-runner.md) |
| Learn how imports and packages are found | [module-formats.md](module-formats.md) |
| Read the TypeScript grammar jsn compiles | [language.md](language.md#the-typescript-grammar) |
| See how jsn is measured against TypeScript's own tests | [compatibility.md](compatibility.md) |
| See programs that use each feature | [examples/typescript](../examples/typescript) |
