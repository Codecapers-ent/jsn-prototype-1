// node:test run: the programmatic runner gives a stream of events. With no
// files it reports an empty, successful run.
import { run } from 'node:test';

try {
  run({ files: 'x' });
} catch (error) {
  console.log('validation', error.code);
}
const stream = run({ files: [] });
console.log('stream', stream.constructor.name, typeof stream.on,
  typeof stream[Symbol.asyncIterator]);
const types = [];
for await (const event of stream) {
  types.push(event.type);
  if (event.type === 'test:summary') {
    console.log('summary', event.data.success, event.data.counts.tests,
      event.data.counts.failed);
  }
}
console.log('events', types);
