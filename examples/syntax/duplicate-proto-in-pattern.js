// An assignment pattern may name `__proto__` more than once; only an object literal may not.
({ __proto__: a, __proto__: b } = o)
