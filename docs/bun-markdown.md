# Bun.markdown

`Bun.markdown` turns Markdown into HTML (`html`), into text a program's own callbacks make (`render`), into React elements (`react`) and into text for a terminal (`ansi`).

Bun's Markdown parser, `src/md` in Bun's repository, is a port of the C library [md4c](https://github.com/mity/md4c). jsn uses md4c 0.6.0 itself, built unmodified: `build.zig.zon` fetches the release and `link_md4c` in `build.zig` compiles `md4c.c` and `entity.c` into each runtime library and the unit tests. In a runtime image, `src/runtime/libc.zig` supplies the C library functions md4c calls, `qsort`, `bsearch`, `memchr` and `realloc` among them.

The code above the parser is a port of Bun's:

| File in `src/runtime/builtins` | What it does | Bun's source |
|---|---|---|
| `bun-markdown-core.zig` | Calls md4c, turns its events into Bun's, makes heading ids, decodes entities and writes HTML | `src/md/html_renderer.rs`, `src/md/helpers.rs`, `src/md/root.rs` |
| `bun-markdown-ansi.zig` | Writes a terminal's text | `src/md/ansi_renderer.rs` |
| `bun-markdown-highlight.zig` | Colors JavaScript in a terminal's code block | `src/bun_core/fmt.rs` |
| `bun-markdown-width.zig` | Measures the columns of UTF-8 text | `src/jsc/bindings/stringWidth.cpp` |
| `bun-markdown.zig` | Reads arguments and options, calls callbacks and makes React elements | `src/runtime/api/MarkdownObject.rs` |

Only `bun-markdown.zig` knows the runtime; the others take and give bytes.

## How a document is rendered

`core.parse` hands md4c a parser structure whose functions are those of `Session(Renderer)`. Each one reads md4c's detail structure, makes a `Block` or `Span` of it and calls the renderer's function of the same name. An error a renderer returns, such as a callback's exception, is kept in the session and md4c is told to stop with a number below zero, the only one it stops for everywhere.

The session also makes up for what md4c tells less of than Bun's parser:

- An autolink's address comes with the `mailto:` or `http://` md4c adds, which `render` and `react` don't show. `classify_autolink` finds the link in the source after the last text to tell.
- A name that is no entity is plain text, as to Bun's parser.
- `\|` inside code or HTML in a table's cell is a bar.

`render` and `react` keep their JavaScript values where the collector finds them: the callbacks and components in the renderer on the native stack, and the children arrays of open elements in a JavaScript array.

Bun reads the options `hardSoftBreaks`, `underline`, `latexMath` and `collapseWhitespace` and does nothing for them, and so does jsn.

## Differences from Bun

md4c and Bun's port of it part in a few places:

- A backslash escape in a link's address, a title or a code block's language is shown without its backslash by `render`, `react` and `ansi`, where Bun shows the source as written. `html` is the same.
- Bun hands a text over in more pieces, one for each mark that turned out to be plain text, so a `text` callback is called more often. Code and HTML that run over a line's end come in one piece with the line feed, where md4c gives a piece for each line and a space between those of code.
- One space before a soft line break is kept by Bun and dropped by md4c.
- A table right after a paragraph's line starts a table in Bun and goes on with the paragraph in md4c.
- A code span that holds an unescaped bar is split into two cells by Bun.
- Wiki links with an empty target or text, with marks in the target or over several lines differ.
- `ansi` shows an image in a local file as its text with `kittyGraphics`, where Bun hands the terminal the file's path.
