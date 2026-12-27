//
// Lists the API of one Bun release from its own type definitions, the bun-types package, and
// writes the programs that scripts/check-compat-bun.sh runs under Bun, node and jsn. Every
// function, constant, class, namespace and member the definitions declare for the Bun global, the
// bun:* modules, import.meta and the global object is one item, apart from what they mark
// @deprecated and what jsn bans. It reads the definitions with TypeScript's parser and runs
// nothing in them. scripts/bun-api.md explains what it lists and the files it writes.
//

import { mkdirSync, readdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { pathToFileURL } from "node:url";

if (process.argv.length !== 5) {
  console.error("Usage: node scripts/bun-api.mjs <typescript-package> <bun-types-package> " +
    "<programs-directory>");
  process.exit(2);
}
const [typescriptDirectory, typesDirectory, programsDirectory] = process.argv.slice(2);
const ts = (await import(pathToFileURL(join(typescriptDirectory, "lib/typescript.js")).href))
  .default;

//
// What the definitions declare, by the scope that holds it: "global", or a module's name such as
// "bun" or "bun:sqlite". A namespace is a scope inside its scope. A name can be declared more
// than once, as a class merged with an interface is, so each name keeps every declaration.
//
class Scope {
  constructor(parent) {
    this.parent = parent;
    this.values = new Map();
    this.types = new Map();
    this.namespaces = new Map();
  }
  static add(map, name, node) {
    if (!map.has(name)) {
      map.set(name, []);
    }
    map.get(name).push(node);
  }
  namespace(name) {
    if (!this.namespaces.has(name)) {
      this.namespaces.set(name, new Scope(this));
    }
    return this.namespaces.get(name);
  }
}
const scopes = new Map([["global", new Scope(null)]]);
function scopeOf(name) {
  const plain = name.replace(/^node:/, "");
  if (!scopes.has(plain)) {
    scopes.set(plain, new Scope(scopes.get("global")));
  }
  return scopes.get(plain);
}

function read(statements, scope) {
  for (const statement of statements) {
    if (ts.isModuleDeclaration(statement)) {
      const body = statement.body;
      if (ts.isStringLiteral(statement.name)) {
        // "*.toml" and the other file extensions are no modules a program names; compat/bun has a
        // behaviour check for each of them.
        if (body && !statement.name.text.startsWith("*")) {
          read(body.statements, scopeOf(statement.name.text));
        }
      } else if (statement.flags & ts.NodeFlags.GlobalAugmentation) {
        read(body.statements, scopes.get("global"));
      } else if (statement.name.text !== "__internal") {
        const inner = scope.namespace(statement.name.text);
        read(body.statements, inner);
        if (inner.values.size > 0) {
          Scope.add(scope.values, statement.name.text, statement);
        }
      }
    } else if (ts.isVariableStatement(statement)) {
      for (const declaration of statement.declarationList.declarations) {
        Scope.add(scope.values, declaration.name.text, declaration);
      }
    } else if (ts.isFunctionDeclaration(statement)) {
      Scope.add(scope.values, statement.name.text, statement);
    } else if (ts.isEnumDeclaration(statement)) {
      Scope.add(scope.values, statement.name.text, statement);
    } else if (ts.isClassDeclaration(statement)) {
      Scope.add(scope.values, statement.name.text, statement);
      Scope.add(scope.types, statement.name.text, statement);
    } else if (ts.isInterfaceDeclaration(statement) || ts.isTypeAliasDeclaration(statement)) {
      Scope.add(scope.types, statement.name.text, statement);
    } else if (ts.isExportAssignment(statement)) {
      Scope.add(scope.values, "default", statement);
    } else if (ts.isExportDeclaration(statement) && statement.exportClause?.elements) {
      for (const element of statement.exportClause.elements) {
        Scope.add(scope.values, element.name.text, element);
      }
    }
  }
}
for (const file of readdirSync(typesDirectory).filter(name => name.endsWith(".d.ts")).sort()) {
  // test-globals.d.ts names the globals `bun test` adds, which no program that runs has.
  if (file !== "test-globals.d.ts") {
    const path = join(typesDirectory, file);
    const source = ts.createSourceFile(path, readFileSync(path, "utf8"), ts.ScriptTarget.Latest,
      true);
    read(source.statements, scopes.get("global"));
  }
}

const isDeprecated = node => ts.getJSDocDeprecatedTag(node) !== undefined ||
  (ts.isVariableDeclaration(node) && ts.getJSDocDeprecatedTag(node.parent.parent) !== undefined);

//
// Finds a type's declarations by its dotted name, from a scope outwards. Bun.X is X in the
// module "bun". A name inside Bun.__internal resolves to nothing: those types only choose between
// Bun's definitions and TypeScript's DOM library, and stand for what node has too.
//
function findType(name, scope) {
  const parts = name.split(".");
  if (parts[0] === "Bun") {
    parts.shift();
    scope = scopes.get("bun");
  }
  for (let at = scope; at; at = at.parent) {
    let inner = at;
    for (const part of parts.slice(0, -1)) {
      inner = inner?.namespaces.get(part);
    }
    const declarations = inner?.types.get(parts[parts.length - 1]);
    if (declarations) {
      return { name: parts.join("."), declarations, scope: inner };
    }
  }
  return null;
}

// A member's key: its name, or "@@dispose" for [Symbol.dispose]. Null for any other computed key,
// an index signature and a call signature.
function memberKey(member) {
  const name = member.name;
  if (!name) {
    return null;
  }
  if (ts.isComputedPropertyName(name)) {
    const symbol = /^Symbol\.(\w+)$/.exec(name.expression.getText());
    return symbol ? "@@" + symbol[1] : null;
  }
  return ts.isPrivateIdentifier(name) || name.text === "prototype" ? null : name.text;
}

//
// Gathers the members of a type: the members of each declaration of a name, those it extends, or
// those of a type literal. Gives a map from key to { declarations, scope, isStatic }.
//
function membersOf(declarations, scope, members = new Map(), seen = new Set()) {
  for (const declaration of declarations) {
    if (seen.has(declaration)) {
      continue;
    }
    seen.add(declaration);
    for (const member of declaration.members ?? []) {
      const key = memberKey(member);
      const flags = ts.canHaveModifiers(member) ? ts.getCombinedModifierFlags(member) : 0;
      if (key === null || flags & ts.ModifierFlags.Private) {
        continue;
      }
      const isStatic = (flags & ts.ModifierFlags.Static) !== 0;
      const id = (isStatic ? "static " : "") + key;
      if (!members.has(id)) {
        members.set(id, { key, isStatic, scope, declarations: [] });
      }
      members.get(id).declarations.push(member);
    }
    for (const clause of declaration.heritageClauses ?? []) {
      for (const base of clause.types) {
        const name = base.expression.getText();
        const found = findType(name, scope);
        // A base class that is a value of its own, or a type node's checklist covers, lists its
        // members itself. Disposable's one member is Symbol.dispose.
        if (/^(Async)?Disposable$/.test(name)) {
          const key = name === "Disposable" ? "@@dispose" : "@@asyncDispose";
          if (!members.has(key)) {
            members.set(key, { key, isStatic: false, scope, declarations: [base] });
          }
        } else if (found && !hasOwnList(found)) {
          membersOf(found.declarations, found.scope, members, seen);
        }
      }
    }
  }
  return members;
}

// The base types whose members have a list of their own: a global with a value, such as Blob or
// Event, the global Error, and a class. Every object that extends one has its members.
function hasOwnList(found) {
  return (found.scope === scopes.get("global") &&
    (found.scope.values.has(found.name) || found.name === "Error")) ||
    found.declarations.some(node => ts.isClassDeclaration(node) &&
      !(ts.getCombinedModifierFlags(node) & ts.ModifierFlags.Abstract));
}

//
// How a program gets one instance of each type whose members it checks, since a member of an
// instance, such as Bun.file("x").exists, is on no class a program can name. Each value is an
// expression that Bun and jsn both run, which may await. It names its modules with string literals,
// opens nothing beyond this machine, and cleans up through `later`, which runs once the program has
// read every item. A type with methods that has no sample here is listed in unreached.tsv.
//
const s3 = `new Bun.S3Client({ accessKeyId: "a", secretAccessKey: "b", bucket: "c",
      endpoint: "http://127.0.0.1:9" })`;
const samples = {
  "Bun.ArrayBufferSink": "new Bun.ArrayBufferSink()",
  "Bun.Archive": "new Bun.Archive({ \"a.txt\": \"a\" })",
  "Bun.BunFile": "Bun.file(import.meta.path)",
  "Bun.BunRequest": `await new Promise((resolve, reject) => {
      const server = Bun.serve({ port: 0, hostname: "127.0.0.1", routes: {
        "/:id": request => { resolve(request); return new Response("ok"); } } });
      later(() => server.stop(true));
      fetch(new URL("/1", server.url)).then(response => response.text()).catch(reject);
    })`,
  "Bun.Cookie": "new Bun.Cookie(\"a\", \"b\")",
  "Bun.CookieMap": "new Bun.CookieMap(\"a=b\")",
  "Bun.CronController": null,
  "Bun.CronJob": `(() => {
      const job = Bun.cron("0 0 1 1 *", () => {});
      later(() => job.stop());
      return job;
    })()`,
  "Bun.CryptoHasher": "new Bun.CryptoHasher(\"sha256\")",
  "Bun.FetchSession": "new Bun.FetchSession()",
  "Bun.FileSink": `(() => {
      const sink = Bun.file("sink.tmp").writer();
      later(async () => { await sink.end(); await Bun.file("sink.tmp").delete(); });
      return sink;
    })()`,
  "Bun.FileSystemRouter": "new Bun.FileSystemRouter({ dir: import.meta.dir, style: \"nextjs\" })",
  "Bun.Glob": "new Bun.Glob(\"*.js\")",
  "Bun.HeapSnapshot": "Bun.generateHeapSnapshot()",
  "Bun.Image": `new Bun.Image(Buffer.from("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlE" +
      "QVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==", "base64"))`,
  "Bun.MatchedRoute": `new Bun.FileSystemRouter({ dir: import.meta.dir, style: "nextjs",
      fileExtensions: [".js"] }).match("/" + import.meta.file.replace(/\\.js$/, ""))`,
  "Bun.ModuleGraph": "new Bun.ModuleGraph()",
  "Bun.NetworkSink": null,
  "Bun.PluginBuilder": `await new Promise(resolve =>
      Bun.plugin({ name: "sample", setup: builder => { resolve(builder); } }))`,
  "Bun.RedisClient": "new Bun.RedisClient(\"redis://127.0.0.1:9\")",
  "Bun.ReservedSQL": null,
  "Bun.ResourceUsage": "Bun.spawnSync([process.execPath, \"--version\"]).resourceUsage",
  "Bun.S3Client": s3,
  "Bun.S3File": s3 + ".file(\"d\")",
  "Bun.SHA256": "new Bun.SHA256()",
  "Bun.SQL": "new Bun.SQL(\"sqlite://:memory:\")",
  "Bun.SQL.ListenSubscription": null,
  "Bun.SQL.MySQLError": `new Bun.SQL.MySQLError("a", { code: "b", errno: 1, sqlState: "c" })`,
  "Bun.SQL.PostgresError": `new Bun.SQL.PostgresError("a", { code: "b", errno: "c", detail: "d",
      hint: "e", severity: "f" })`,
  "Bun.SQL.Query": "new Bun.SQL(\"sqlite://:memory:\")`select 1 as one`",
  "Bun.SQL.SQLiteError": `await new Bun.SQL("sqlite://:memory:")\`select * from a\`
      .catch(error => error)`,
  "Bun.SavepointSQL": `await new Bun.SQL("sqlite://:memory:").begin(sql =>
      sql.savepoint(async inner => ({ inner }))).then(({ inner }) => inner)`,
  "Bun.Server": `(() => {
      const server = Bun.serve({ port: 0, hostname: "127.0.0.1", fetch: () => new Response("") });
      later(() => server.stop(true));
      return server;
    })()`,
  "Bun.ServerWebSocket": `await new Promise(resolve => {
      const server = Bun.serve({ port: 0, hostname: "127.0.0.1",
        fetch: (request, self) => self.upgrade(request) ? undefined : new Response(""),
        websocket: { open: resolve, message() {} } });
      const client = new WebSocket("ws://127.0.0.1:" + server.port);
      later(() => { client.close(); server.stop(true); });
    })`,
  "Bun.Socket": `await (async () => {
      const listener = Bun.listen({ port: 0, hostname: "127.0.0.1", socket: { data() {} } });
      const socket = await Bun.connect({ port: listener.port, hostname: "127.0.0.1",
        socket: { data() {} } });
      later(() => { socket.end(); listener.stop(true); });
      return socket;
    })()`,
  "Bun.TCPSocketListener": `(() => {
      const listener = Bun.listen({ port: 0, hostname: "127.0.0.1", socket: { data() {} } });
      later(() => listener.stop(true));
      return listener;
    })()`,
  "Bun.UnixSocketListener": `(() => {
      const listener = Bun.listen({ unix: "listener.sock", socket: { data() {} } });
      later(() => listener.stop(true));
      return listener;
    })()`,
  "Bun.Subprocess": `(() => {
      const child = Bun.spawn(["cat"], { stdin: "pipe" });
      later(() => child.kill());
      return child;
    })()`,
  "Bun.SyncSubprocess": "Bun.spawnSync([\"true\"])",
  "Bun.Terminal": `(() => {
      const terminal = new Bun.Terminal({});
      later(() => terminal.close());
      return terminal;
    })()`,
  "Bun.TransactionSQL": `await new Bun.SQL("sqlite://:memory:").begin(async sql => ({ sql }))
      .then(({ sql }) => sql)`,
  "Bun.Transpiler": null,
  "Bun.WebView": null,
  "Bun.Worker": null,
  "Bun.$.ShellPromise": "Bun.$`true`",
  "Bun.$.ShellOutput": "await Bun.$`true`.quiet()",
  "Bun.$.ShellError": "await Bun.$`false`.quiet().catch(error => error)",
  "Bun.udp.ConnectedSocket": `await (async () => {
      const socket = await Bun.udpSocket({ connect: { hostname: "127.0.0.1", port: 9 } });
      later(() => socket.close());
      return socket;
    })()`,
  "Bun.udp.Socket": `await (async () => {
      const socket = await Bun.udpSocket({});
      later(() => socket.close());
      return socket;
    })()`,
  "MessageChannel": "new MessageChannel()",
  "HTMLRewriterTypes.Comment": rewriterSample("comments"),
  "HTMLRewriterTypes.Doctype": rewriterSample("doctype", true),
  "HTMLRewriterTypes.DocumentEnd": rewriterSample("end", true),
  "HTMLRewriterTypes.Element": rewriterSample("element"),
  "HTMLRewriterTypes.EndTag": `await new Promise(resolve => new HTMLRewriter().on("p", {
      element: element => { element.onEndTag(resolve); } }).transform("<p>text</p>"))`,
  "HTMLRewriterTypes.Text": rewriterSample("text"),
  "bun:sqlite.Database": "new ((await import(\"bun:sqlite\")).Database)(\":memory:\")",
  "bun:sqlite.SQLiteError": `await (async () => {
      const { Database, SQLiteError } = await import("bun:sqlite");
      try {
        new Database(":memory:").query("select * from a");
      } catch (error) {
        if (error instanceof SQLiteError) {
          return error;
        }
        throw error;
      }
    })()`,
  "bun:sqlite.Statement":
    "new ((await import(\"bun:sqlite\")).Database)(\":memory:\").query(\"select 1 as one\")",
  "bun:jsc.BytecodeOrderStats": null,
  "bun:jsc.HeapStats": "(await import(\"bun:jsc\")).heapStats()",
  "bun:jsc.MemoryUsage": "(await import(\"bun:jsc\")).memoryUsage()",
  "bun:test.AsymmetricMatchersBuiltinNegated": "(await import(\"bun:test\")).expect.not",
  "bun:test.JestMock.Mock": "(await import(\"bun:test\")).mock(() => 1)",
  "bun:test.JestMock.MockFunctionState": "(await import(\"bun:test\")).mock(() => 1).mock",
  "bun:test.MatchersBuiltin": "(await import(\"bun:test\")).expect(1)",
};
function rewriterSample(handler, isDocument = false) {
  const on = isDocument ? "onDocument({" : "on(\"p\", {";
  return `await new Promise(resolve => new HTMLRewriter().${on} ${handler}: item => {
      resolve(item); } }).transform("<!doctype html><p>text<!-- comment --></p>"))`;
}

//
// The features CLAUDE.md bans, whose items are taken out of the checklist and counted in
// removed.tsv. A name covers itself and everything under it.
//
const banned = [
  {
    feature: "`bun:ffi`, and `Database.setCustomSQLite` and `Database.loadExtension` of " +
      "`bun:sqlite`, which load native libraries and call into them, which jsn bans",
    names: ["bun:ffi", "bun:sqlite.Database.setCustomSQLite",
      "bun:sqlite.Database.prototype.loadExtension"],
  },
  {
    feature: "`Bun.build` and `Bun.Transpiler`, which need a parser for source text in the runtime",
    names: ["Bun.build", "Bun.Transpiler"],
  },
  { feature: "`ShadowRealm`, which compiles and runs source text", names: ["ShadowRealm"] },
];

const programs = new Map();
const deprecated = new Set();
const unreached = new Map();
const listed = new Set();

//
// Adds one item: its category, its name in the checklist, where a program starts from ("global",
// "meta", "module <name>" or "sample <type>"), the keys from there and how the last one is read:
// "typeof", or "in" for a member of a class's prototype or of a sample.
//
function add(category, name, root, path, how, declarations) {
  if ((declarations.length > 0 && declarations.every(isDeprecated)) ||
    [...deprecated].some(gone => under(name, gone))) {
    deprecated.add(name);
    return false;
  }
  if (listed.has(name)) {
    return true;
  }
  listed.add(name);
  const index = banned.findIndex(({ names }) => names.some(entry => under(name, entry)));
  const key = index === -1 ? category : index;
  if (!programs.has(key)) {
    programs.set(key, []);
  }
  programs.get(key).push([name, root, path, how]);
  return index === -1;
}
const under = (name, parent) => name === parent || name.startsWith(parent + ".") ||
  name.startsWith(parent + "[") || name === "import \"" + parent + "\"";
const memberName = (parent, key) => key.startsWith("@@") ?
  parent + "[Symbol." + key.slice(2) + "]" : parent + "." + key;

// The type a program reads a value through: the false branch of Bun.__internal's choice between
// its own type and the DOM library's.
function unwrap(type) {
  if (type && ts.isTypeReferenceNode(type) &&
    /UseLibDomIfAvailable$/.test(type.typeName.getText())) {
    return unwrap(type.typeArguments[1]);
  }
  return type && ts.isParenthesizedTypeNode(type) ? unwrap(type.type) : type;
}

//
// Adds the members of an instance: from the type's sample when it has one, and otherwise from its
// class's prototype, when `classRoot` says where the class is.
//
function addInstance(category, typeName, display, found, classRoot) {
  const members = membersOf(found.declarations, found.scope);
  const sample = samples[typeName];
  for (const { key, isStatic, declarations } of members.values()) {
    if (isStatic) {
      continue;
    }
    const name = memberName(display + ".prototype", key);
    if (sample) {
      add(category, name, "sample " + typeName, [key], "in", declarations);
    } else if (classRoot) {
      add(category, name, classRoot.root, [...classRoot.path, "prototype", key], "in",
        declarations);
    }
  }
}

// Adds a value and everything under it. `within` holds the types the value is a member of, so a
// type whose members have its own type, such as describe.only.skip, is listed one level deep.
function addValue(category, name, root, path, declarations, scope, depth = 0, within = []) {
  if (!add(category, name, root, path, "typeof", declarations)) {
    return;
  }
  for (const declaration of declarations) {
    if (ts.isClassDeclaration(declaration)) {
      const found = { declarations: scope.types.get(declaration.name.text), scope };
      const inner = depth === 0 && !name.startsWith("bun:") ? name : category;
      for (const member of membersOf(found.declarations, scope).values()) {
        if (member.isStatic) {
          add(inner, memberName(name, member.key), root, [...path, member.key], "typeof",
            member.declarations);
        }
      }
      addInstance(inner, name, name, found, { root, path });
    } else if (ts.isModuleDeclaration(declaration)) {
      const inner = scope.namespaces.get(declaration.name.text);
      const innerCategory = name.startsWith("Bun.") ? name.split(".").slice(0, 2).join(".") :
        category;
      for (const [key, values] of inner.values) {
        addValue(innerCategory, name + "." + key, root, [...path, key], values, inner, depth + 1);
      }
    } else if (ts.isVariableDeclaration(declaration) || ts.isPropertySignature(declaration) ||
      ts.isPropertyDeclaration(declaration)) {
      addTypeMembers(category, name, root, path, unwrap(declaration.type), scope, depth, within);
    }
  }
}

// Adds what a value's type declares: a constructor's statics and prototype, or an object's members.
function addTypeMembers(category, name, root, path, type, scope, depth, within) {
  if (!type) {
    return;
  }
  if (ts.isIntersectionTypeNode(type)) {
    for (const part of type.types) {
      addTypeMembers(category, name, root, path, unwrap(part), scope, depth, within);
    }
    return;
  }
  const inner = name.startsWith("Bun.") ? name.split(".").slice(0, 2).join(".") : category;
  let members;
  if (ts.isTypeLiteralNode(type)) {
    const instance = type.members.find(member => member.name?.getText() === "prototype") ??
      type.members.find(member => ts.isConstructSignatureDeclaration(member));
    const instanceName = instance?.type && ts.isTypeReferenceNode(instance.type) ?
      instance.type.typeName.getText() : null;
    const found = instanceName ? findType(instanceName, scope) : null;
    if (found) {
      addInstance(inner, name, name, found, { root, path });
    }
    members = membersOf([type], scope);
  } else if (ts.isTypeReferenceNode(type)) {
    const found = findType(type.typeName.getText(), scope);
    const typeName = found && "Bun." + found.name;
    // A value that is an instance of a class or of a type with a sample, such as Bun.redis or
    // Bun.stdout, has its members listed there.
    // Bun.env's members are whatever the environment holds.
    if (!found || /(^|\.)(ImportMeta|Process)?Env$/.test(found.name) ||
      found.declarations.some(node => ts.isClassDeclaration(node)) || typeName in samples ||
      within.includes(found.declarations)) {
      return;
    }
    within = [...within, found.declarations];
    members = membersOf(found.declarations, found.scope);
  } else {
    return;
  }
  for (const { key, declarations, scope: at } of members.values()) {
    addValue(inner, memberName(name, key), root, [...path, key], declarations, at, depth + 1,
      within);
  }
}

// The Bun global, then each bun:* module.
add("Bun", "Bun", "global", ["Bun"], "typeof", []);
for (const [name, declarations] of scopes.get("bun").values) {
  addValue("Bun", "Bun." + name, "global", ["Bun", name], declarations, scopes.get("bun"));
}
for (const id of [...scopes.keys()].filter(name => name === "bun" || name.startsWith("bun:"))
  .sort()) {
  add(id === "bun" ? "Bun" : id, "import \"" + id + "\"", "module " + id, [], "typeof", []);
  if (id !== "bun") {
    for (const [name, declarations] of scopes.get(id).values) {
      addValue(id, id + "." + name, "module " + id, [name], declarations, scopes.get(id));
    }
  }
}
// The packages Bun has built in under their npm names, which its type definitions leave to the
// packages' own.
for (const id of ["undici", "ws"]) {
  add("Built-in packages", "import \"" + id + "\"", "module " + id, [], "typeof", []);
}

// The types of instances that only a sample reaches.
for (const [typeName, sample] of Object.entries(samples)) {
  const [first, ...rest] = typeName.split(".");
  const scope = first === "Bun" ? scopes.get("bun") : scopes.get(first) ?? scopes.get("global");
  const found = findType((scope === scopes.get("global") ? [first, ...rest] : rest).join("."),
    scope);
  if (!found) {
    throw new Error("The definitions have no type " + typeName + ", which has a sample.");
  }
  const category = first === "Bun" ? typeName.split(".").slice(0, 2).join(".") :
    first === "HTMLRewriterTypes" ? "HTMLRewriter" : first;
  if (sample && typeName !== "MessageChannel") {
    addInstance(category, typeName, typeName, found, null);
  }
}
// Every type with a method that no item covers, so nothing is left out unseen.
for (const [prefix, scope] of [["Bun", scopes.get("bun")],
  ...[...scopes].filter(([name]) => name.startsWith("bun:"))]) {
  const visit = (at, path) => {
    for (const [name, declarations] of at.types) {
      const full = [...path, name].join(".");
      const methods = [...membersOf(declarations.filter(node => !ts.isTypeAliasDeclaration(node)),
        at).values()].filter(member => member.declarations.some(node =>
        ts.isMethodSignature(node) || ts.isMethodDeclaration(node)));
      if (methods.length > 0 && ![...listed].some(item => under(item, full)) &&
        !banned.some(({ names }) => names.some(entry => under(full, entry)))) {
        unreached.set(full, methods.length);
      }
    }
    for (const [name, inner] of at.namespaces) {
      visit(inner, [...path, name]);
    }
  };
  visit(scope, [prefix]);
}

// What Bun adds to the global object, to import.meta, to process and to node's modules. Many of
// these names are node's too; check-compat-bun.sh leaves those out, since the other checklists
// count what node has.
for (const [name, declarations] of scopes.get("global").values) {
  if (!["WebAssembly", "Bun"].includes(name)) {
    addValue("Globals", name, "global", [name], declarations, scopes.get("global"), 1);
  }
}
for (const [type, category, name, root, path] of [
  ["ImportMeta", "import.meta", "import.meta", "meta", []],
  ["NodeJS.Process", "Globals", "process", "global", ["process"]],
  ["Uint8ArrayConstructor", "Globals", "Uint8Array", "global", ["Uint8Array"]],
  ["ErrorConstructor", "Globals", "Error", "global", ["Error"]],
  ["ArrayConstructor", "Globals", "Array", "global", ["Array"]],
  ["PromiseConstructor", "Globals", "Promise", "global", ["Promise"]],
  ["RegExpConstructor", "Globals", "RegExp", "global", ["RegExp"]],
]) {
  const found = findType(type, scopes.get("global"));
  for (const { key, declarations, scope } of membersOf(found.declarations, found.scope).values()) {
    addValue(category, memberName(name, key), root, [...path, key], declarations, scope, 2);
  }
}
for (const [type, module] of [["Uint8Array"], ["ArrayBuffer"], ["SharedArrayBuffer"],
  ["ReadableStream", "stream/web"], ["Blob", "buffer"], ["URLSearchParams", "url"]]) {
  const found = findType(type, module ? scopes.get(module) : scopes.get("global"));
  addInstance("Globals", type, type, found, { root: "global", path: [type] });
}
// Bun's own Worker and WebSocket, which globals.d.ts hides behind the choice findType leaves alone.
for (const type of ["WebSocket", "Worker"]) {
  addInstance("Globals", type, type, findType("Bun." + type, scopes.get("bun")),
    { root: "global", path: [type] });
}
for (const type of ["BunHeadersOverride", "BunRequestOverride", "BunResponseOverride"]) {
  const name = type.slice(3, -8);
  const members = type === "BunHeadersOverride" ? ["toJSON", "count", "getAll"] : ["textStream"];
  for (const key of members) {
    add("Globals", name + ".prototype." + key, "global", [name, "prototype", key], "in", []);
  }
}
add("Globals", "process.versions.bun", "global", ["process", "versions", "bun"], "typeof", []);
for (const [name, declarations] of scopes.get("fs/promises").values) {
  addValue("Globals", "node:fs/promises." + name, "module node:fs/promises", [name], declarations,
    scopes.get("fs/promises"), 1);
}

//
// A program that reads every item of a category and prints `<name> <tab> <typeof or true/false>`,
// or `throws` when reading it throws. With `probe` set, it calls each function instead, and is the
// stub probe scripts/compat-lib.sh describes.
//
function programSource(items, probe) {
  const roots = [...new Set(items.map(item => item[1]))];
  const loaders = roots.filter(root => root.startsWith("module ")).map(root => {
    const id = JSON.stringify(root.slice(7));
    return `  ${JSON.stringify(root)}: async () => ({ value: await import(${id}) }),`;
  });
  const makers = roots.filter(root => root.startsWith("sample ")).map(root =>
    `  ${JSON.stringify(root)}: async () => ({ value: ${samples[root.slice(7)]} }),`);
  return `const cleanups = [];
const later = cleanup => cleanups.push(cleanup);
// Each root is made as { value }, since a value can be a promise itself, as a query is, and must
// not be awaited.
const roots = {
  "global": async () => ({ value: globalThis }),
  "meta": async () => ({ value: import.meta }),
${[...loaders, ...makers].join("\n")}
};
const got = new Map();
// Gives a root once made, or throws when making it fails or takes over two seconds.
async function rootOf(name) {
  if (!got.has(name)) {
    let timer;
    const late = new Promise((resolve, reject) => {
      timer = setTimeout(() => reject(new Error("late")), 2000);
    });
    got.set(name, await Promise.race([roots[name](), late]).catch(error => ({ error })));
    clearTimeout(timer);
  }
  if ("error" in got.get(name)) {
    throw got.get(name).error;
  }
  return got.get(name);
}
const keyOf = key => key.startsWith("@@") ? Symbol[key.slice(2)] : key;
const items = ${JSON.stringify(items).replaceAll("],[", "],\n  [")};
${probe ? probeLoop : typeofLoop}`;
}

const typeofLoop = `for (const [name, root, path, how] of items) {
  let result;
  try {
    let { value } = await rootOf(root);
    for (const key of path.slice(0, -1)) {
      value = value[keyOf(key)];
    }
    if (path.length === 0) {
      result = typeof value;
    } else {
      const last = keyOf(path[path.length - 1]);
      result = how === "in" ? String(last in Object(value)) : typeof value[last];
    }
  } catch {
    result = "throws";
  }
  console.log(name + "\\t" + result);
}
for (const cleanup of cleanups) {
  try {
    await cleanup();
  } catch {}
}
process.exit(0);
`;

const probeLoop = `for (const [name, root, path] of items) {
  let holder;
  let value;
  try {
    ({ value } = await rootOf(root));
    for (const key of path) {
      holder = value;
      value = Object(value)[keyOf(key)];
    }
  } catch {
    continue;
  }
  await probe(name, holder, value);
}
finishProbe();
`;
// The code every stub probe starts with, which gives it probe and finishProbe.
const probePrelude = readFileSync(new URL("stub-probe.js", import.meta.url), "utf8");

for (const folder of ["removed", "probes"]) {
  mkdirSync(join(programsDirectory, folder), { recursive: true });
}
const rank = name => name === "Bun" ? 0 : name.startsWith("Bun.") ? 1 :
  name.startsWith("bun:") ? 2 : 3;
const categories = [...programs.keys()].filter(key => typeof key === "string")
  .sort((a, b) => rank(a) - rank(b) || a.localeCompare(b, "en"));
categories.forEach((category, index) => {
  const base = String(index + 1).padStart(3, "0");
  const items = programs.get(category);
  writeFileSync(join(programsDirectory, base + ".js"), programSource(items, false));
  writeFileSync(join(programsDirectory, base + ".category"), category + "\n");
  writeFileSync(join(programsDirectory, base + ".count"), items.length + "\n");
  // The names of these categories can be node's too, so check-compat-bun.sh asks node as well.
  if (["Globals", "import.meta", "HTMLRewriter"].includes(category)) {
    writeFileSync(join(programsDirectory, base + ".shared"), "");
  }
  writeFileSync(join(programsDirectory, "probes", base + ".js"),
    probePrelude + programSource(items, true));
});
banned.forEach(({ feature }, index) => {
  const base = join(programsDirectory, "removed", String(index + 1).padStart(3, "0"));
  writeFileSync(base + ".js", programSource(programs.get(index) ?? [], false));
  writeFileSync(base + ".feature", feature + "\n");
});
writeFileSync(join(programsDirectory, "deprecated.txt"), [...deprecated].sort().join("\n") + "\n");
writeFileSync(join(programsDirectory, "unreached.tsv"), [...unreached].map(([name, count]) =>
  name + "\t" + count).join("\n") + "\n");
const count = categories.reduce((total, category) => total + programs.get(category).length, 0);
console.log("Listed " + count + " names in " + categories.length + " programs, leaving out " +
  deprecated.size + " deprecated ones.");
