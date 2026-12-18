// node:test basics: suites, hooks, skip and todo, diagnostics, subtests,
// plan, a callback test and an expected failure. The reporter lines carry
// durations, which the smoke test normalises.
import test, { describe, it, before, after, beforeEach, afterEach } from 'node:test';
import assert from 'node:assert/strict';

describe('arithmetic', () => {
  before(() => console.log('before suite'));
  after(() => console.log('after suite'));
  beforeEach(() => console.log('before each'));
  afterEach(() => console.log('after each'));

  it('adds numbers', (t) => {
    t.diagnostic('checking addition');
    assert.strictEqual(1 + 2, 3);
  });

  it('multiplies numbers', async (t) => {
    await t.test('by zero', () => {
      assert.strictEqual(5 * 0, 0);
    });
    assert.strictEqual(2 * 3, 6);
  });

  it.skip('not ready yet', () => {
    throw new Error('must not run');
  });

  it.todo('division');
});

test('top level passes', (t) => {
  t.plan(1);
  t.assert.ok(true);
});

test('callback style', (t, done) => {
  setTimeout(done, 1);
});

test.expectFailure('known bug', () => {
  assert.strictEqual(1, 2);
});
