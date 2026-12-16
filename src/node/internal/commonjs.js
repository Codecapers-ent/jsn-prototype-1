// The CommonJS loader: `require`, `module` and the module cache, for the CommonJS modules jsn
// compiles ahead of time. The compiler compiles each CommonJS module as an ES module whose body
// calls this module's default export with its import.meta and a function that maps each
// specifier the module requires with a string literal to the index of the module it names (see
// src/lib/commonjs.zig). That gives the module its `module` object, and `require` then evaluates
// the module it asks for through import.meta.jsn.evaluateModule, which runs the module's
// compiled code the first time. Nothing is compiled at run time: a module only a computed
// specifier names must be part of the program already. docs/module-formats.md explains it.

import path from "node:path";

const native = import.meta.jsn;

// The Module of each CommonJS module that has started running, by module index.
const registry = new Map();

// require.cache: the same modules by filename.
const cache = { __proto__: null };

// The modules whose require is running, innermost last, for module.parent and the require
// stack of an error.
const requireStack = [];

// The specifier to module index function of each module.
const tableKey = Symbol("jsn.requireTable");

let mainModule;

// The require table of each ES module that makes requires, by module index: the function the
// compiler wrote that gives the module index of each specifier the module requires.
const esmTables = new Map();

// Called first by an ES module that makes requires with createRequire, with its import.meta and
// its require table, so a require made for its file finds what the compiler compiled in for it.
export function registerRequires(meta, table) {
  esmTables.set(native.moduleIndexOf(meta), table);
}

// The built-in modules a program can require, as node:module's builtinModules lists them.
// Node 26's list of its built-in modules, whether jsn gives them yet or not, without those node
// deprecates, which jsn leaves out: _http_* (DEP0199),
// _tls_common and _tls_wrap (DEP0192), constants (DEP0008), domain (DEP0032), punycode (DEP0040)
// and sys (DEP0025).
export const builtinModules = [
  "_stream_duplex", "_stream_passthrough", "_stream_readable", "_stream_transform", "_stream_wrap",
  "_stream_writable", "assert", "assert/strict", "async_hooks", "buffer", "child_process",
  "cluster", "console", "crypto", "dgram", "diagnostics_channel", "dns", "dns/promises", "events",
  "fs", "fs/promises", "http", "http2", "https", "inspector", "inspector/promises", "module",
  "net", "os", "path", "path/posix", "path/win32", "perf_hooks", "process", "querystring",
  "readline", "readline/promises", "repl", "stream", "stream/consumers", "stream/promises",
  "stream/web", "string_decoder", "timers", "timers/promises", "tls", "trace_events", "tty",
  "url", "util", "util/types", "v8", "vm", "wasi", "worker_threads", "zlib",
];

// The modules node has only under the node: scheme.
const schemeOnlyModules = ["node:sea", "node:sqlite", "node:test", "node:test/reporters"];

function invalidArgType(name, expected, actual) {
  let received;
  if (actual == null) {
    received = ` Received ${actual}`;
  } else if (typeof actual === "function") {
    received = ` Received function ${actual.name}`;
  } else if (typeof actual === "object") {
    received = actual.constructor?.name ? ` Received an instance of ${actual.constructor.name}` : ` Received ${typeof actual}`;
  } else {
    let shown = String(actual).slice(0, 25);
    if (String(actual).length > 25) shown += "...";
    if (typeof actual === "string") shown = `'${shown}'`;
    received = ` Received type ${typeof actual} (${shown})`;
  }
  const error = new TypeError(`The "${name}" argument must be ${expected}.${received}`);
  error.code = "ERR_INVALID_ARG_TYPE";
  return error;
}

// The module that first required each module.
const parents = new WeakMap();

// node's Module.
export function Module(id = "", parent) {
  this.id = id;
  this.path = path.dirname(id);
  this.exports = {};
  this.filename = null;
  this.loaded = false;
  this.children = [];
  updateChildren(parent, this, false);
  // node's module.parent is deprecated (DEP0144), so jsn keeps the parent to itself, for the
  // require stack of an error.
  parents.set(this, parent);
}

Module.prototype.require = function require(id) {
  if (typeof id !== "string") {
    throw invalidArgType("id", "of type string", id);
  }
  if (id === "") {
    const error = new TypeError("The argument 'id' must be a non-empty string. Received ''");
    error.code = "ERR_INVALID_ARG_VALUE";
    throw error;
  }
  return requireFrom(this, id);
};

Module._cache = cache;
Module.builtinModules = builtinModules;

function updateChildren(parent, child, scan) {
  const children = parent?.children;
  if (children && !(scan && children.includes(child))) {
    children.push(child);
  }
}

// `file` with every separator a "/", as the compiler writes the paths of the modules it compiles
// in on every platform, so a path that node:path builds with "\\" on Windows still finds them.
function slashes(file) {
  return path.sep === "\\" ? file.replaceAll("\\", "/") : file;
}

// node's Module._nodeModulePaths: the node_modules folders a module in `from` looks in.
export function nodeModulePaths(from) {
  from = slashes(path.resolve(from));
  if (from === "/") {
    return ["/node_modules"];
  }
  const paths = [];
  const parts = from.split("/");
  for (let index = parts.length; index > 0; index--) {
    if (parts[index - 1] === "node_modules") {
      continue;
    }
    const prefix = parts.slice(0, index).join("/");
    paths.push(prefix + "/node_modules");
  }
  paths.push("/node_modules");
  return paths.filter((folder, index) => folder !== "/node_modules" || index === paths.length - 1);
}

// The module the source the compiler writes around a CommonJS module asks for: its own Module,
// registered so a require of it in a cycle gets its exports as they are.
// The require table and function of each CommonJS module that has run, by module index, so a
// module whose code threw runs again when it is required again, as node runs it again.
const factories = new Map();

// Called by the source the compiler writes around a CommonJS module, with the module's
// import.meta, its require table and the function holding its code: makes the module's `module`
// object and runs its code.
export default function loader(meta, table, factory) {
  const index = native.moduleIndexOf(meta);
  factories.set(index, { table, factory });
  const module = createModule(index, table);
  runFactory(module, factory);
  return module;
}

// Makes the `module` object of CommonJS module `index`, whose parent is the module requiring it,
// and puts it in the cache.
function createModule(index, table) {
  const filename = native.modulePath(index);
  const parent = requireStack.length > 0 ? requireStack[requireStack.length - 1] : undefined;
  const module = new Module(index === 0 ? "." : filename, parent);
  module.filename = filename;
  module.path = path.dirname(filename);
  module.paths = nodeModulePaths(module.path);
  Object.defineProperty(module, tableKey, { value: table });
  registry.set(index, module);
  cache[filename] = module;
  if (index === 0) {
    mainModule = module;
  }
  return module;
}

// Runs a CommonJS module's code. Node runs it with `this` its exports, which it deprecates
// (DEP0092), so jsn leaves `this` undefined, as in an ES module.
function runFactory(module, factory) {
  factory.call(undefined, module.exports, makeRequireFunction(module), module, module.filename, module.path);
}

// Takes module `index`, whose code threw, out of the cache and out of its parent's children.
function forget(index, parent) {
  const failed = registry.get(index);
  if (!failed) {
    return;
  }
  registry.delete(index);
  delete cache[failed.filename];
  const children = parent?.children;
  const position = Array.isArray(children) ? children.indexOf(failed) : -1;
  if (position !== -1) {
    children.splice(position, 1);
  }
}

loader.finish = function finish(module) {
  module.loaded = true;
  return module.exports;
};

// The value of the named export `name` of a CommonJS module whose module.exports is `exports`.
loader.named = function named(exports, name) {
  if (exports !== null && (typeof exports === "object" || typeof exports === "function")) {
    return exports[name];
  }
  return undefined;
};

// Makes the `require` function a CommonJS module gets.
function makeRequireFunction(module) {
  const require = function require(id) {
    return module.require(id);
  };
  function resolve(request, options) {
    if (typeof request !== "string") {
      throw invalidArgType("request", "of type string", request);
    }
    return resolveFilename(module, request);
  }
  resolve.paths = function paths(request) {
    if (typeof request !== "string") {
      throw invalidArgType("request", "of type string", request);
    }
    if (isBuiltin(request)) {
      return null;
    }
    if (request.startsWith("./") || request.startsWith("../") || request === "." || request === "..") {
      return [module.path];
    }
    return module.paths.slice();
  };
  require.resolve = resolve;
  require.main = mainModule;
  require.cache = cache;
  return require;
}

// Whether `name` names a built-in module a program can require.
export function isBuiltin(name) {
  if (typeof name !== "string") {
    return false;
  }
  if (schemeOnlyModules.includes(name)) {
    return true;
  }
  const bare = name.startsWith("node:") ? name.slice(5) : name;
  return builtinModules.includes(bare);
}

// The index of the module `request` names for `parent`, or -1.
function indexOf(parent, request) {
  const table = parent[tableKey];
  let index = table ? table(request) : -2;
  if (index === -2) {
    index = resolveAtRunTime(parent, request);
  }
  return index;
}

// Finds a module for a specifier the compiler could not see: among the modules compiled into the
// program, the way require looks for a file.
function resolveAtRunTime(parent, request) {
  if (isBuiltin(request)) {
    const bare = request.startsWith("node:") ? request.slice(5) : request;
    return native.moduleIndexOfPath("node:" + bare);
  }
  if (request.startsWith("node:")) {
    return -1;
  }
  const isPath = request.startsWith("./") || request.startsWith("../") || request.startsWith("/") ||
    request === "." || request === "..";
  const bases = isPath
    ? [slashes(path.resolve(parent.path ?? native.cwd(), request))]
    : (parent.paths ?? nodeModulePaths(native.cwd())).map((folder) => slashes(path.join(folder, request)));
  for (const base of bases) {
    for (const candidate of [base, base + ".js", base + ".json", base + "/index.js", base + "/index.json"]) {
      const index = native.moduleIndexOfPath(candidate);
      if (index >= 0) {
        return index;
      }
    }
  }
  return -1;
}

function requireStackOf(parent) {
  const stack = [];
  for (let module = parent; module; module = parents.get(module)) {
    if (module.filename) {
      stack.push(module.filename);
    }
  }
  return stack;
}

function notFound(parent, request) {
  const stack = requireStackOf(parent);
  let message = `Cannot find module '${request}'`;
  if (stack.length > 0) {
    message += "\nRequire stack:\n- " + stack.join("\n- ");
  }
  const error = new Error(message);
  error.code = "MODULE_NOT_FOUND";
  error.requireStack = stack;
  return error;
}

function resolveFilename(parent, request) {
  const index = indexOf(parent, request);
  if (index < 0) {
    throw notFound(parent, request);
  }
  const filename = native.modulePath(index);
  if (filename.startsWith("node:")) {
    return request;
  }
  return filename;
}

function requireFrom(parent, request) {
  const index = indexOf(parent, request);
  if (index < 0 && request.startsWith("node:")) {
    const error = new Error(`No such built-in module: ${request}`);
    error.code = "ERR_UNKNOWN_BUILTIN_MODULE";
    throw error;
  }
  if (index < 0) {
    throw notFound(parent, request);
  }
  const cached = registry.get(index);
  if (cached) {
    updateChildren(parent, cached, true);
    return cached.exports;
  }
  const filename = native.modulePath(index);
  if (filename.startsWith("node:")) {
    return native.evaluateModule(index).default;
  }
  let namespace;
  requireStack.push(parent);
  try {
    const ran = factories.get(index);
    if (ran) {
      // A CommonJS module whose code threw the last time it was required runs again.
      const module = createModule(index, ran.table);
      runFactory(module, ran.factory);
      module.loaded = true;
      return module.exports;
    }
    namespace = native.evaluateModule(index);
  } catch (error) {
    forget(index, parent);
    throw error;
  } finally {
    requireStack.pop();
  }
  const wrapped = registry.get(index);
  if (wrapped) {
    return wrapped.exports;
  }
  // A JSON file or an ES module: node keeps a module for it in the cache too.
  const module = new Module(filename, parent);
  module.filename = filename;
  module.path = path.dirname(filename);
  module.paths = nodeModulePaths(module.path);
  if (filename.endsWith(".json")) {
    module.exports = namespace.default;
  } else if ("module.exports" in namespace) {
    module.exports = namespace["module.exports"];
  } else {
    module.exports = native.requireFacade(index);
  }
  module.loaded = true;
  registry.set(index, module);
  cache[filename] = module;
  return module.exports;
}

// node:module's createRequire: a require for the module at `filename`, a path or a file: URL,
// which finds the modules compiled into the program.
export function createRequire(filename) {
  let file = filename;
  if (typeof file === "object" && file !== null && typeof file.href === "string") {
    file = file.href;
  }
  if (typeof file !== "string") {
    throw invalidArgType("filename", "a file URL object, file URL string, or absolute path string", filename);
  }
  if (file.startsWith("file://")) {
    file = decodeURIComponent(file.slice(7));
    if (/^\/[A-Za-z]:\//.test(file)) {
      // A Windows file: URL, file:///C:/..., names the path C:/...
      file = file.slice(1);
    }
  } else if (!path.isAbsolute(file)) {
    const error = new TypeError(`The argument 'filename' must be a file URL object, file URL string, or absolute path string. Received ${JSON.stringify(filename)}`);
    error.code = "ERR_INVALID_ARG_VALUE";
    throw error;
  }
  file = slashes(file);
  const directory = file.endsWith("/") ? file : path.dirname(file);
  const module = new Module(file);
  module.filename = file;
  module.path = directory;
  module.paths = nodeModulePaths(directory);
  const table = esmTables.get(native.moduleIndexOfPath(file));
  if (table) {
    Object.defineProperty(module, tableKey, { value: table });
  }
  return makeRequireFunction(module);
}
