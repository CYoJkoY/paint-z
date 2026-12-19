import assert from 'node:assert/strict';
import { deriveHistoryLayout } from '../web/history-layout.js';

function reference(nodes, currentId) {
  const byId = new Map(nodes.map((node) => [node.id, node]));
  const depths = new Map();
  for (const node of nodes) {
    let depth = 0;
    for (let id = node.parent; id != null && byId.has(id); id = byId.get(id).parent) depth += 1;
    depths.set(node.id, depth);
  }
  const activePath = new Set();
  for (let id = currentId; id != null && byId.has(id); id = byId.get(id).parent) activePath.add(id);
  return { depths, activePath };
}

const tree = [
  { id: 10, parent: null },
  { id: 11, parent: 10 },
  { id: 12, parent: 11 },
  { id: 13, parent: 10 },
  { id: 14, parent: 13 },
  { id: 15, parent: null },
];
for (const currentId of [10, 12, 14, 15, 999]) {
  const actual = deriveHistoryLayout(tree, currentId);
  const expected = reference(tree, currentId);
  assert.deepEqual([...actual.depths], [...expected.depths]);
  assert.deepEqual([...actual.activePath], [...expected.activePath]);
}

const count = 20_000;
const longHistory = Array.from({ length: count }, (_, id) => ({ id, parent: id ? id - 1 : null }));
let lookups = 0;
const measuredNodes = longHistory.map((node) => ({
  id: node.id,
  get parent() {
    lookups += 1;
    return node.parent;
  },
}));
const { depths, activePath } = deriveHistoryLayout(measuredNodes, count - 1);
assert.equal(depths.get(count - 1), count - 1);
assert.equal(depths.get(0), 0);
assert.equal(activePath.size, count);
assert.ok(lookups <= count * 2, `history layout read ${lookups} parent links for ${count} nodes`);
console.log(`PASS: history layout visits a 20,000-node active path in ${lookups} parent reads`);
