# CLAUDE.md

## No dynamically compiled code

jsn compiles every program ahead of time, and it must never compile or run code from a string at run time. That rules out `eval`, `Function` and `new Function` with code strings, the `AsyncFunction`, `GeneratorFunction` and `AsyncGeneratorFunction` constructors, and any other way to turn text into code while a program runs. Each of these must stay an error: a compile error where jsn can see it, otherwise an `EvalError` when it runs. `Function()` with no arguments compiles nothing and may keep working. Don't add an interpreter, a JIT or anything else that would make these work, and leave their compatibility checks out instead of fixing them (see `docs/scope.md`). The same goes for the parts such a feature would need: the runtime holds no parser or lowering for source text, never writes machine code into memory or makes memory executable, and the executables import no function for it, such as `pthread_jit_write_protect_np` or `FlushInstructionCache`. Don't add them back, even unused.

## Document every feature's implementation

Every feature added to jsn needs its implementation documented in `docs/`, in the same change: how it works, where the code is and what a person about to change it must know. A change to how an existing feature works updates its documentation too. [docs/how-it-works.md](docs/how-it-works.md) and [docs/runtime.md](docs/runtime.md) link to every doc that explains part of the implementation.

## Diagrams

Diagrams in `.md` files are Mermaid diagrams, in a fenced code block marked `mermaid`, so GitHub draws them and they stay text that a diff can show.

## Security concerns and JavaScript design flaws

A stricter mode is planned that fixes the known security and usability problems of JavaScript. Two docs collect what it should fix:

- [docs/security.md](docs/security.md) lists the features jsn keeps for compatibility that carry a security risk, such as `__proto__` and the RegExp legacy statics.
- [docs/design-flaws.md](docs/design-flaws.md) lists JavaScript's design flaws and weird behaviours, such as `==` coercion, `typeof null` and automatic semicolon insertion.

Keep both up to date: when work on jsn turns up a new security concern, design flaw or weird behaviour, add it to the right doc as you find it, with what it is, why it is a problem, where jsn implements it if it does and what the stricter mode could do about it.
