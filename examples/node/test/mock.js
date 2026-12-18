// node:test mock: mock functions, methods, getters, properties and timers.
import { mock, test } from 'node:test';
import assert from 'node:assert/strict';

const add = mock.fn((a, b) => a + b);
console.log('add', add(1, 2), add.mock.calls.length, add.mock.calls[0].arguments);
add.mock.mockImplementation(() => 99);
console.log('mocked add', add(1, 2));
add.mock.resetCalls();
console.log('calls after reset', add.mock.calls.length);

const service = {
  greet() { return 'hello'; },
  get size() { return 3; },
  label: 'original',
};
mock.method(service, 'greet', () => 'mocked');
mock.getter(service, 'size', () => 7);
mock.property(service, 'label', 'mocked label');
console.log('mocked service', service.greet(), service.size, service.label);
mock.restoreAll();
console.log('restored service', service.greet(), service.size, service.label);

mock.timers.enable({ apis: ['setTimeout', 'Date'], now: 1000 });
let fired = 0;
setTimeout(() => { fired += 1; }, 500);
console.log('now', Date.now(), 'fired', fired);
mock.timers.tick(500);
console.log('now', Date.now(), 'fired', fired);
mock.timers.reset();

test('mock assertions', (t) => {
  const spy = t.mock.fn();
  spy('a');
  spy('b', 2);
  t.assert.called(spy);
  t.assert.callCount(spy, 2);
  t.assert.lastCalledWith(spy, 'b', 2);
  t.assert.nthCalledWith(spy, 1, 'a');
  assert.strictEqual(spy.mock.calls[1].result, undefined);
});
