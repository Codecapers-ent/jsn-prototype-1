# `using` declarations

A `using` declaration binds a name, like `const`, to a value that is disposed of when the block that holds it ends: its `Symbol.dispose` method runs, whether the block ends normally, by `return`, `break` or `continue`, or by an error. An `await using` declaration does the same with `Symbol.asyncDispose`, falling back to `Symbol.dispose`, and awaits the result. Values are disposed of last declared first, `null` and `undefined` are skipped, and a value with no method throws a `TypeError` where it is declared. When disposing throws, the error is joined to the block's own error in a `SuppressedError`. This is ECMAScript 2026's explicit resource management, and TypeScript reads it with a type annotation on each name. Both parsers read it, and the rest of the compiler and the runtime are shared.

```js
{
  using file = open("notes");          // disposed of second
  await using link = connect("db");    // disposed of first, and awaited
  work(file, link);
}
```

## Parsing

`using` is a contextual keyword, `Keyword.using` in `tokenizer.zig`, and a name everywhere it does not start a declaration, so `let using = 1` and `using.x` keep their meaning. Each parser has its own copy of the code, in `parse-statements.zig` and `ts-parse-statements.zig`; keep the two in step.

- **`using`.** `is_using_declaration_start` sees one when `using` is followed, on its line, by a name that is not a reserved word (`__is_using_binding_start`). `parse_using_declaration` then reads the list of bindings. Each binds a name, never a pattern, and needs an initializer. The TypeScript copy also reads a `: type` after the name and drops it. The tree holds a `VariableDeclaration` with `kind` `using`.
- **`await using`.** `is_await_using_start` sees `await` where it is an operator. Telling `await using x = y` from the expression `await using` (the name `using` awaited) needs the token after `using`, which is two tokens past `await`, and the parsers look one token ahead. So `parse_await_using_statement` moves past `await` first. If a declaration follows, it reads one with `kind` `await using`. Otherwise it leaves the `await`'s location in the parser's `pending_await_location` and parses an expression statement, and `parse_unary_expression` in `parse-operators.zig` (or `ts-parse-operators.zig`) finds the location there and builds the `AwaitExpression` around its operand, so `await using.a + 1` parses as `(await using.a) + 1`.
- **Where they may stand.** `__parse_switch_check_using` in `parse-control-flow.zig` refuses either directly in a `case` or `default` clause, as the specification does. A `using` or `await using` declaration may stand in the head of a `for` or `for-of` statement, and `for await (using x of items)` too. `parse_for_statement` in `parse-control-flow.zig` (and `ts-parse-control-flow.zig`) sees one when `using` is followed by a name, or `await using` by a name, and hands it to `__parse_for_using`. A single name followed by `of` makes a for-of head with no initializer. `in` there is refused with "A for-in statement cannot declare a `using` binding.", as the specification does. Otherwise every name needs an initializer, read without `in`, and the `for` statement goes on after the `;`. `for (using of items)` still reads `using` as a name for-of, while `for (using of = x; ; )` declares a binding named `of`.

## Scope analysis

`scope-analysis.zig` declares each name of a `using` or `await using` declaration as a `const_binding`, in the block's lexical scope, so assigning to it is a `TypeError` and the duplicate-name check covers it. An `await using` at the top level of a module makes the module async, like a top-level `await` (`__analyse_node_note_await`).

## Lowering

`lower_statement_items` in `lower-statements.zig` lowers the items of a block, a function body, a `case` list or the module's body. It lowers items one by one until the first `using` or `await using` declaration, then hands that item and the rest to `lower_using_items`, which wraps them the way `lower_try` wraps a `try` block with a `finally` clause:

```mermaid
flowchart TD
    A["jsn_using_stack(is_async)"] --> B["the rest of the items, each using value added with jsn_using_add"]
    B -->|"ends, returns, breaks or continues"| D["jsn_using_dispose(stack, thrown)"]
    B -->|"throws"| C["jsn_catch_completion: thrown = the error"]
    C --> D
    D -->|"async stack"| E["await the promise it returns"]
    D --> F["emit_finally_dispatch: go on where the items were leaving to"]
    E --> F
```

- **In loop heads.** `lower_using_region` is the shared wrapper: it makes the stack, pushes the `finally` control entry, runs the body it is given and disposes the stack, so `break`, `continue` and `return` leave through it like any `finally` block. `lower_using_items` gives it the rest of a block's items. A `for` statement with `using` in its head gives it the whole loop (`__lower_for_using_body` in `lower-statements.zig`), so the values are disposed of once, when the loop ends. A `for-of` or `for await` statement gives it each turn: `lower_for_each` in `lower-iteration.zig` wraps the binding of the turn's value and the body (`__lower_using_iteration`), so each value is disposed of at the end of its turn, before the next value is read, and a `break` disposes of the current one before the iterator is closed.
- The stack is a `DisposableStack`, or an `AsyncDisposableStack` when any of the rest of the items is an `await using` declaration (`__lower_using_items_first_await`). The function's `using_stack` slot holds it while the items lower, and `lower_variable_declaration` calls `__lower_variable_declaration_add_using`, which emits `jsn_using_add(stack, value, is_await)` before it binds the name.
- The items run inside a `finally` entry on the control stack, so `return`, `break` and `continue` leave through the disposal, and the handler catches a thrown error into `thrown`, which starts as the empty value.
- `jsn_using_dispose` disposes of the stack and gives back the empty value, or throws. For an async stack it returns a promise, which is awaited with `jsn_await`, or with `lower_top_level_await` in the body of an async module. Then `emit_finally_dispatch`, the tail that `lower_try` uses too, rethrows `thrown` or carries on with the `return`, `break` or `continue` that left the block.
- A generator closed early by its consumer leaves through the same path, since its `return` runs the `finally` entries.

## Runtime

The exports are in `src/runtime/exports.zig`: `jsn_using_stack`, `jsn_using_add` and `jsn_using_dispose`. They call `create_using_stack`, `add_using_value`, `dispose_using_stack` and `dispose_using_stack_async` in `src/runtime/builtins/disposable-stack.zig`, which reuse the code of `DisposableStack` and `AsyncDisposableStack`:

- `use_resource` is the body of `use()`, which reads the dispose method, checks it is callable and records the value. `add_using_value` passes it the kind of record: `method` for `using` in a sync block, `sync_method` for an `await using` value with only `Symbol.dispose`, and `unawaited` for a `using` value in a block with an async stack, whose result is not awaited. The specification still awaits once, for `undefined`, after such values when no awaited value followed them, and `continue_async_dispose` does that too.
- `dispose_resources` is the body of `dispose()`. It takes `earlier`, the block's own error, joins each error thrown while disposing to it in a `SuppressedError`, newest outermost, and throws only when a value's method threw. `jsn_using_dispose` treats the empty value and the completion object of a `return` as no error.
- `start_async_dispose` is the body of `disposeAsync()`. Its state keeps `earlier` in the slot `async_state.earlier`, and the promise rejects only when the error at the end is not that earlier error, which the lowering's dispatch rethrows itself.

## Tests

The parser tests are in `parse-statements.test.zig`, `ts-parse-statements.test.zig`, `parse-control-flow.test.zig` and `ts-parse-control-flow.test.zig`, the lowering tests in `lower-statements.test.zig`, the scope tests in `scope-analysis.test.zig` and the runtime tests in `disposable-stack.test.zig`. `examples/typescript/using` runs through [test-typescript-using.sh](../scripts/test-typescript-using.md), and `examples/language/block-scope/using-declarations.js` and `using-in-loops.js` through `test-language-block-scope.sh`.
