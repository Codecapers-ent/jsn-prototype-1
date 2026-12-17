//
// Errors in `using` declarations: a value with no Symbol.dispose method throws a TypeError,
// and an error thrown while disposing is joined to the block's own error in a
// SuppressedError.
//

function failing(name: string): Disposable {
  return {
    [Symbol.dispose](): void {
      throw new Error(name + " failed to close");
    },
  };
}

try {
  using bad = failing("bad");
  throw new Error("the block failed");
} catch (error) {
  const suppressed = error as SuppressedError;
  console.log(suppressed.name);
  console.log("error:", (suppressed.error as Error).message);
  console.log("suppressed:", (suppressed.suppressed as Error).message);
}

try {
  using a = failing("a"), b = failing("b");
} catch (error) {
  const outer = error as SuppressedError;
  console.log(outer.name, (outer.error as Error).message, "over",
    (outer.suppressed as Error).message);
}

try {
  using number = 5 as unknown as Disposable;
  console.log("not reached");
} catch (error) {
  console.log("a value without Symbol.dispose throws", (error as Error).name);
}

try {
  using alone = failing("alone");
} catch (error) {
  console.log("one error is thrown as it is:", (error as Error).message);
}
