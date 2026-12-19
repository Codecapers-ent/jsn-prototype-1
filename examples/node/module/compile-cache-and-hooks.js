// node:module's compile cache functions and registerHooks: the status constants, the checks of
// their arguments, flushCompileCache and getCompileCacheDir, and the handle registerHooks
// returns, which deregister takes off again. jsn compiles every module ahead of time, so
// enableCompileCache reports the cache as not enabled and the hooks are never called.
import Module, { constants, enableCompileCache, flushCompileCache, getCompileCacheDir, registerHooks } from "node:module";

function attempt(run) {
  try {
    console.log("ok", run());
  } catch (error) {
    console.log(error.name, error.code, error.message);
  }
}

const status = constants.compileCacheStatus;
console.log(Object.keys(status), Object.values(status), Object.isFrozen(status), Object.getPrototypeOf(status));
console.log(Module.constants === constants, Module.registerHooks === registerHooks);
console.log(enableCompileCache.length, flushCompileCache.length, getCompileCacheDir.length, registerHooks.length);
attempt(() => enableCompileCache(5));
attempt(() => enableCompileCache({ directory: 5 }));
attempt(() => flushCompileCache("yes"));
console.log(flushCompileCache(), flushCompileCache(true), getCompileCacheDir());
attempt(() => registerHooks());
attempt(() => registerHooks({ resolve: 5 }));
attempt(() => registerHooks({ load: "x" }));
const hooks = registerHooks({ resolve(specifier, context, next) { return next(specifier, context); } });
console.log(typeof hooks.deregister, Object.keys(hooks), hooks.deregister === hooks[Symbol.dispose]);
console.log(hooks.deregister(), hooks.deregister());
