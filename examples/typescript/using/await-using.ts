//
// `await using` declarations: each value's Symbol.asyncDispose method, or its
// Symbol.dispose method, runs and is awaited when its block ends, last declared first.
//

const log: string[] = [];

function connection(name: string): AsyncDisposable {
  return {
    async [Symbol.asyncDispose](): Promise<void> {
      await Promise.resolve();
      log.push("disconnect " + name);
    },
  };
}

function handle(name: string): Disposable {
  return {
    [Symbol.dispose](): void {
      log.push("release " + name);
    },
  };
}

async function query(): Promise<string> {
  {
    await using database = connection("database");
    using file = handle("file");
    await using cache = handle("cache");
    await using nothing = null;
    log.push("query");
  }
  log.push("after the block");
  return log.join(", ");
}

const awaitResult = await query();
console.log(awaitResult);

async function failing(): Promise<void> {
  await using broken = {
    async [Symbol.asyncDispose](): Promise<void> {
      throw new Error("close failed");
    },
  };
  throw new Error("work failed");
}

try {
  await failing();
} catch (error) {
  const suppressed = error as SuppressedError;
  console.log(suppressed.name, (suppressed.error as Error).message, "over",
    (suppressed.suppressed as Error).message);
}

await using session = {
  async [Symbol.asyncDispose](): Promise<void> {
    console.log("the module's session closed");
  },
};
console.log("the module ends");
