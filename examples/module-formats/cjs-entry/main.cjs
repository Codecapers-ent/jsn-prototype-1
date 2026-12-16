#!/usr/bin/env node
// A .cjs entry is CommonJS whatever its package.json says, and may start with a hashbang line.
const helper = require("./helper.mjs");
console.log(helper.message, typeof require, typeof module, __filename.endsWith("main.cjs"));
