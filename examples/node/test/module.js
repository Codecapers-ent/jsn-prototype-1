// The node:test module surface: its exports, names and lengths, and the
// objects it holds.
import test from 'node:test';

console.log('exports', Object.keys(test));
console.log('types', typeof test, typeof test.describe, typeof test.it,
  typeof test.run, typeof test.mock, typeof test.snapshot, typeof test.assert);
console.log('names', test.name, test.describe.name, test.skip.name,
  test.before.name, test.getTestContext.name, test.run.name);
console.log('lengths', test.length, test.skip.length, test.before.length,
  test.getTestContext.length, test.run.length);
console.log('identities', test === test.it, test.describe === test.suite,
  test.test === test, test.skip === test.describe.skip);
console.log('mock methods', Object.getOwnPropertyNames(Object.getPrototypeOf(test.mock)));
console.log('mock own', Object.getOwnPropertyNames(test.mock));
console.log('timers methods',
  Object.getOwnPropertyNames(Object.getPrototypeOf(test.mock.timers)));
console.log('snapshot keys', Object.keys(test.snapshot));
console.log('assert keys', Object.keys(test.assert));
console.log('getTestContext outside a test', test.getTestContext());

test.assert.register('isEven', (value) => {
  if (value % 2 !== 0) {
    throw new Error('not even');
  }
});

test('registered assertion', (t) => {
  t.assert.isEven(4);
  console.log('context', t.name, t.fullName, t.attempt, t.passed, t.error,
    t.workerId, t.tags, typeof t.diagnostic, typeof t.waitFor);
  console.log('context keys',
    Object.getOwnPropertyNames(Object.getPrototypeOf(t)));
});
