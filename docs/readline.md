# node:readline and node:readline/promises

`node:readline`, in `src/runtime/builtins/node-readline.zig`, is node's
`lib/readline.js` and `lib/internal/readline/` from v26.15.0 written in Zig,
function by function, with `lib/readline/promises.js` for the promises
interface and the `Readline` class. It gives `Interface`, `clearLine`,
`clearScreenDown`, `createInterface`, `cursorTo`, `emitKeypressEvents`,
`moveCursor` and `promises`, in node's export order, with the same values in
the default export object. `node:readline/promises` gives `Interface`,
`Readline` and `createInterface`, and its default export is the object
`readline.promises` holds.

## The interface classes

Node has three interface constructors. The base `Interface` class over
`EventEmitter` holds the methods both interfaces share: `columns`,
`setPrompt`, `getPrompt`, `setupHistoryManager`, `prompt`, `close`, `pause`,
`resume`, `write`, `clearLine` and `getCursorPos`, then the async iterator
and `Symbol.dispose`. The exported `Interface` is a plain function over that
class, as node's legacy constructor is, so a call without `new` makes an
interface and its `prototype` property is writable; it adds the callback
`question`, with node's promisify custom symbol, and the legacy accessors and
methods node keeps on its prototype, such as `_decoder`, `_line_buffer` and
`_ttyWrite`. The promises `Interface` is a class over the base, as node's is,
so a call without `new` throws, and its `question` gives a promise.

An interface's own properties are defined in node's order: `isCompletionEnabled`,
`escapeCodeTimeout` and `tabSize`, the `EventEmitter` properties, then
`input`, `output`, `completer`, `terminal`, `crlfDelay`, `historyManager`,
the `history`, `historyIndex` and `historySize` accessors, and, for a terminal
interface, `line` and `cursor`. The state behind them sits in a holder record
in a `WeakMap`, and the accessors and methods keep the holder and the
interface's properties in step, so a program's assignment to `line`, `cursor`
or `history` is seen by the next key, as node's is.

`createInterface` takes node's two forms: an options object with a truthy
`input`, or the input, output, completer and terminal arguments. The options
are read and validated in node's order: the signal, the history list and its
size, the tab size, the prompt, the escape code timeout, the crlf delay, the
completer, and whether the interface is a terminal one, which is the
`terminal` option where it is given and the output's `isTTY` where it is not.
A completer whose length is not two is wrapped for the legacy interface, as
node wraps it. Nothing node deprecates is given.

```mermaid
flowchart LR
    create["createInterface(options)"] --> validate["validate signal, history,<br>tab size, prompt, timeouts"]
    validate --> terminal{"terminal?"}
    terminal -->|yes| keys["emitKeypressEvents,<br>raw mode, resize listener"]
    terminal -->|no| lines["data listener,<br>line splitter"]
    keys --> edit["key editing, history,<br>completion, refresh"]
    lines --> emit["line and history events,<br>question answers"]
```

## Lines, questions and the async iterator

A line interface decodes its input through a `StringDecoder`, swallows a line
feed that follows a carriage return within `crlfDelay`, and splits on
carriage returns, line feeds and the unicode line and paragraph separators.
Each complete line answers a waiting question, restoring the prompt the
question replaced, or is emitted as a `line` event. The end of the input
delivers a partial line and closes the interface; a waiting question is not
answered by the end of the input, as node's is not.

`question` writes its query, takes an options object with a signal, and
throws `ERR_USE_AFTER_CLOSE` on a closed interface. An already-aborted signal
starts no question; aborting while waiting writes a carriage return and line
feed, frees the line, and, for the promises interface, rejects with node's
abort error. `prompt`, `pause` and `resume` emit their events in node's
order, and `close` pauses the input, takes its listeners off, puts a terminal
input out of raw mode, ends the async iterator and emits `close`. A waiting
question is left waiting by `close`, as node's leaves it.

The async iterator is made on first use and given again after, as node's is.
It hears `line` events from when it is made, so a line that answers a
question does not reach it, a line before it was made does not reach it, and
an iterator made after the interface closed never settles, as node's does.
`return` closes the interface and gives a done result; `throw` records its
error for the next `next` call to reject with, and gives `undefined`.

## Terminal editing, history and completion

A terminal interface hears keypresses on its input, puts a terminal input in
raw mode through its `setRawMode`, which a `node:tty` `ReadStream` gives, and
hears `resize` on its output. Each key edits the line as node's does:
insertion, cursor and word movement, deletion by character, word and line,
the kill ring and yank, undo and redo, multiline movement, history walking
with substring search, and tab completion through the completer, listing the
completions two spaces apart where a second tab asks for them. The refresh
sequences written to the output are node's, with the prompt, the line, wide
and zero-width characters, tabs and line wrapping counted as node counts
them by the tables of `src/runtime/character-widths.zig`, which
[gen-character-widths.mjs](../scripts/gen-character-widths.md) generates, and a dumb terminal, where `TERM` is `dumb`, gets node's simpler
refresh. `write` feeds text or a key object through the same paths, and
`getCursorPos` gives the cursor's column and row.

History is kept newest first, cut to `historySize`, with duplicates removed
where `removeHistoryDuplicates` is set, and a `history` event carries the
list after each line a terminal interface submits. The history manager an
interface holds is an instance of node's `ReplHistory` class, with its
navigation methods and accessors over the same list.

## Keypresses and the cursor functions

`emitKeypressEvents` decodes a stream's input into `keypress` events as
node's decoder does: plain and control characters, meta keys, escape, CSI and
SS3 sequences, function keys in their three forms, modifier digits, and
unknown sequences named `undefined`, holding a partial sequence for the next
chunk or for `escapeCodeTimeout` where node holds it. The data listener
stands only while a keypress listener waits, through the stream's
`newListener` and `removeListener` events, as node's does.

`cursorTo`, `moveCursor`, `clearLine` and `clearScreenDown` are the cursor
functions of `internal/readline/callbacks.js`, shared with `node:tty`'s
`WriteStream` methods: the callback is validated first, a missing stream
queues the callback on the next tick with `null` and gives `true`, and
otherwise the escape sequence is written and what `write` gives is given
back. The promises `Readline` class queues the same sequences, validating
its arguments as integers, until `commit` writes them joined with the
promise's resolve function as the write callback, or `rollback` drops them;
with `autoCommit` each sequence is written on the next tick.

## Where it departs from node

No history file is read or written: `setupHistoryManager` and the history
manager keep the list in memory, where node's manager reads and writes the
history file it is given, so a program that names a history file gets no file
work and no error from it. The async iterator holds no
`Symbol(nodejs.watermarkData)`, which node's iterator holds for its stream
watermark. The private symbol methods of node's base class are not
reproduced; the legacy names on the exported prototype are, and a method
called on a value that is no interface throws `ERR_INVALID_THIS` where node's
private field read throws its own `TypeError`. `process.stdin`,
`process.stdout` and `process.stderr` are not tty streams yet, as
[tty.md](tty.md) explains, so an interface over them is a terminal interface
only where the output's `isTTY` or the `terminal` option makes it one, and
raw mode is set only where the input gives `setRawMode`, as a `node:tty`
`ReadStream` does.
