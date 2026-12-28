//
// Prints acorn's syntax tree of a module in the format of `jsn --parse`, which
// src/lib/syntax-tree-printer.zig writes: one line per node, indented two spaces deeper than its
// parent, its field name first, then its type, its name or value and its flags. Fields come in the
// order acorn adds them to the node, as the printer gives them, so the two outputs can be compared
// byte for byte. scripts/check-test262-parser.sh runs it as `<acorn-directory>/tree.mjs`.
//
// Usage: node scripts/acorn-tree.mjs <file> [<acorn-directory>]
//        node scripts/acorn-tree.mjs --batch <list-file> [<acorn-directory>]
//
// <acorn-directory> holds node_modules/acorn (default /tmp/acorncheck). On a syntax error it
// prints acorn's message to standard error and exits with code 1. With --batch it reads lines of
// `<file>\t<output-file>` from <list-file> and writes each file's tree to its output file, or
// an empty output file on a syntax error, in one process, as scripts/check-test262-parser.sh
// needs for thousands of files.
//

import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { pathToFileURL } from "node:url";

const batch = process.argv[2] === "--batch";
const [path, acornDirectory = "/tmp/acorncheck"] = process.argv.slice(batch ? 3 : 2);
if (path === undefined) {
  process.stderr.write("Usage: node scripts/acorn-tree.mjs <file> [<acorn-directory>]\n" +
    "       node scripts/acorn-tree.mjs --batch <list-file> [<acorn-directory>]\n");
  process.exit(2);
}
const acorn = await import(pathToFileURL(join(acornDirectory, "node_modules/acorn/dist/acorn.mjs")));

// The fields that never print: positions, and values the printer leaves out.
const skippedFields = new Set(["type", "start", "end", "loc", "range", "sourceType", "directive"]);

//
// Returns what a node's line holds after its field name: the type, then its name or value, then
// each string field as `name=value` and each true flag as its name, in acorn's order of fields.
//
function nodeHead(node) {
  switch (node.type) {
    case "Identifier":
    case "PrivateIdentifier":
      return node.type + " " + node.name;
    case "Literal":
      if (typeof node.value === "string") {
        return "Literal " + JSON.stringify(node.value);
      }
      if (node.regex !== undefined || node.bigint !== undefined || typeof node.value === "number") {
        return "Literal " + node.raw;
      }
      return "Literal " + String(node.value);
    case "TemplateElement": {
      let head = "TemplateElement";
      if (node.value.cooked !== null && node.value.cooked !== undefined) {
        head += " cooked=" + JSON.stringify(node.value.cooked);
      }
      head += " raw=" + JSON.stringify(node.value.raw);
      return node.tail ? head + " tail" : head;
    }
  }
  let head = node.type;
  for (const [field, value] of Object.entries(node)) {
    if (skippedFields.has(field)) {
      continue;
    }
    if (typeof value === "string") {
      head += " " + field + "=" + value;
    } else if (value === true) {
      head += " " + field;
    }
  }
  return head;
}

//
// Returns the fields of a node that hold nodes or lists of nodes, in acorn's order. The fields of
// Identifier, Literal and TemplateElement are all printed in their heads.
//
function nodeChildren(node) {
  if (node.type === "Identifier" || node.type === "PrivateIdentifier" ||
    node.type === "Literal" || node.type === "TemplateElement") {
    return [];
  }
  const children = [];
  for (const [field, value] of Object.entries(node)) {
    if (skippedFields.has(field)) {
      continue;
    }
    if (Array.isArray(value)) {
      if (value.length > 0) {
        children.push([field, value]);
      }
    } else if (value !== null && typeof value === "object" && typeof value.type === "string") {
      children.push([field, value]);
    }
  }
  return children;
}

//
// Writes the tree to lines with a stack of steps rather than by recursion, so a deep tree, such as
// a long chain of `+`, cannot run the native stack out. A step is a node with its field name (null
// for an item of a list) and depth, or a list field's line.
//
//
// Returns the tree of `source` as `jsn --parse` prints it, or throws acorn's SyntaxError.
//
function treeOf(source) {
  const lines = [];
  const steps = [{ node: null, field: null, depth: 0, program: true }];
  const program = acorn.parse(source, { ecmaVersion: 2025, sourceType: "module" });
  steps[0].node = program;
  while (steps.length > 0) {
    const step = steps.pop();
    const indentation = "  ".repeat(step.depth);
    if (step.list !== undefined) {
      lines.push(indentation + step.field + ":");
      for (let position = step.list.length - 1; position >= 0; position -= 1) {
        steps.push({ node: step.list[position], field: null, depth: step.depth + 1 });
      }
      continue;
    }
    const prefix = step.field === null ? "" : step.field + ": ";
    if (step.node === null) {
      lines.push(indentation + prefix + "null");
      continue;
    }
    lines.push(indentation + prefix + nodeHead(step.node));
    const children = nodeChildren(step.node);
    for (let position = children.length - 1; position >= 0; position -= 1) {
      const [field, value] = children[position];
      if (Array.isArray(value)) {
        steps.push({ list: value, field, depth: step.depth + 1 });
      } else {
        steps.push({ node: value, field, depth: step.depth + 1 });
      }
    }
  }
  return lines.join("\n") + "\n";
}

if (batch) {
  for (const line of readFileSync(path, "utf8").split("\n")) {
    if (line === "") continue;
    const [file, output] = line.split("\t");
    let tree = "";
    try {
      tree = treeOf(readFileSync(file, "utf8"));
    } catch (error) {
      if (!(error instanceof SyntaxError)) throw error;
    }
    writeFileSync(output, tree);
  }
} else {
  let tree;
  try {
    tree = treeOf(readFileSync(path, "utf8"));
  } catch (error) {
    if (!(error instanceof SyntaxError)) throw error;
    process.stderr.write(error.message + "\n");
    process.exit(1);
  }
  process.stdout.write(tree);
}
