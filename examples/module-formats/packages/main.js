// Packages in node_modules: "exports" with import and require conditions, subpaths and patterns,
// "main", a scoped package, a package with no package.json, the package's own name, and its
// "imports".
import conditions from "conditions";
import { feature } from "patterns/features/alpha.js";
import oldStyle from "old-style";
import tool from "@scope/tool";
import bare from "no-package";
import self from "app/lib";
import internal from "#internal";
import fromImports from "#conditions";
import featured from "#features/featured";
import { createRequire } from "node:module";

const require = createRequire(import.meta.url);
console.log("import", conditions, feature, oldStyle, tool, bare);
console.log("require", require("conditions"), require("old-style"), require("conditions/extra"));
console.log("self", self, internal, fromImports, featured);
