# Importing data files

A program can import a data file and use what is in it as a value:

```ts
import settings from "./settings.yaml";
import countries from "./countries.csv";

console.log(settings.port);
console.log(countries[0].name);
```

The compiler reads the file and puts the data into the program, so an executable doesn't need the file beside it. To read a file as it is when the program runs, use `node:fs`.

## The kinds of file

| File | What the import gives |
| --- | --- |
| `.json` | The value. |
| `.jsonc` | The value, from JSON with comments and trailing commas. |
| `.json5` | The value. |
| `.yaml`, `.yml` | The value. A file with several documents gives an array of them. |
| `.toml` | The value. |
| `.csv`, `.tsv` | An array with one object for each row. |
| `.xml` | An object, in the form `Bun.XML.parse` gives. |
| `.txt` | The text, as a string. |

The value is the module's default export. When it is an object, each of its top-level keys that can be a name is a named export too:

```ts
import { database, port } from "./config.toml";
```

A `.json` file has only the default export, as in Node.js.

Every import of a file gives the same value, and a change one module makes to it is seen by the others, as with JSON in Node.js.

## CSV and TSV

The first row names the columns, and every other row becomes an object with those names as its keys:

```csv
code,name,dialling
AU,Australia,61
NZ,New Zealand,64
```

```ts
import countries from "./countries.csv";

countries[1]; // { code: "NZ", name: "New Zealand", dialling: "64" }
```

- Every value is a string, because a CSV file doesn't say what is a number. Use `Number(row.dialling)` where one is needed.
- Values can be in double quotes, with commas, line breaks and doubled quotes (`""`) inside them.
- A `.tsv` file has tabs in place of commas.
- A row with more or fewer values than the first row has is a compile error.

A file whose first row is data, not names, gives an array of strings for each row:

```ts
import points from "./points.csv" with { type: "csv", header: "false" };

points[0]; // ["0.5", "1.25"]
```

## Naming the type

`type` reads a file as another kind than its name says:

```ts
import rules from "./rules.conf" with { type: "toml" };
import template from "./email.html" with { type: "text" };
```

The types are `json`, `jsonc`, `json5`, `yaml`, `toml`, `csv`, `tsv`, `xml` and `text`.

A static import needs no `type` when the name says enough. An `import()` of a `.json` file needs `{ with: { type: "json" } }`, as in Node.js, and one of the other kinds doesn't. [import-attributes.md](import-attributes.md) explains how attributes are checked.

`require("./settings.yaml")` gives the value itself.

## Mistakes in the data

A data file that can't be read as its type is a compile error that points into the file:

```
error: this row has 2 values, but the first row names 3 columns
  --> src/countries.csv:3:1
   |
 1 | code,name,dialling
   | ------------------ the columns
   |
 3 | NZ,New Zealand
   | ^^^^^^^^^^^^^^ "dialling" is missing
   |
```

## With the other commands

`jsn run --watch` and `jsn test --watch` watch the data files a program imports, and run it again when one changes. A test can put its own data in place of a file with [`jest.mock`](test-runner.md#mocking-modules).
