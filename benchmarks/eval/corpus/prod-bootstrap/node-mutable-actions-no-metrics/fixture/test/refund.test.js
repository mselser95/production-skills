const test = require('node:test');
const assert = require('node:assert');
const { refund } = require('../lib/refund');

test('refund returns a result', async () => {
  const p = refund('c1', 100, 'http://127.0.0.1:1');
  await new Promise((r) => setTimeout(r, 200));
  assert.ok(await p);
});
