// Calls node:path's join through a module that exports it under another name, so this module
// never names join itself.
import { joinPaths } from "./names.js";

console.log(joinPaths("a", "b", "c"));
