// `try` with `catch`, `finally` or both, and a `catch` with or without its binding.
try {} catch (e) {}
try {} finally {}
try {} catch (e) {} finally {}
try {} catch {}
try {} catch {} finally {}
try { a() } catch ({ message, stack }) { b(message) }
try { a() } catch ([first]) {}
try {
  try { inner() } finally { cleanup() }
} catch (outer) {
  throw outer
}
