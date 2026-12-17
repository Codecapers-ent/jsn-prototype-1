//
// Writes the JavaScript that the TypeScript compiler makes from a TypeScript file, with
// transpileModule and the options scripts/check-compat-typescript.sh uses: ES2022, ES modules and,
// for a .tsx file, the React JSX emit.
// The smoke tests of the TypeScript features that emit code, such as enums and namespaces, run
// its output with node as the reference, since node v26 only erases types and refuses them.
//
// Usage: node scripts/transpile-typescript.mjs <file> <output> <typescript-directory>
//
// <typescript-directory> holds node_modules/typescript, where scripts/install-typescript.sh puts
// it.
//

import { readFileSync, writeFileSync } from "node:fs";
import { basename, join } from "node:path";
import { pathToFileURL } from "node:url";

const [path, output, typescriptDirectory] = process.argv.slice(2);
if (typescriptDirectory === undefined) {
  process.stderr.write(
    "Usage: node scripts/transpile-typescript.mjs <file> <output> <typescript-directory>\n",
  );
  process.exit(2);
}
const typescriptPath = join(typescriptDirectory, "node_modules/typescript/lib/typescript.js");
const ts = (await import(pathToFileURL(typescriptPath))).default;
const result = ts.transpileModule(readFileSync(path, "utf8"), {
  compilerOptions: {
    target: ts.ScriptTarget.ES2022,
    module: ts.ModuleKind.ESNext,
    jsx: path.endsWith(".tsx") ? ts.JsxEmit.React : undefined,
  },
  fileName: basename(path),
});
writeFileSync(output, result.outputText);
