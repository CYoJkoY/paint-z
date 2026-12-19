export function deriveHistoryLayout(nodes, currentId) {
  const byId = new Map(nodes.map((node) => [node.id, node]));
  const depths = new Map();
  for (const node of nodes) {
    if (depths.has(node.id)) continue;
    const chain = [];
    let cursor = node;
    while (cursor && !depths.has(cursor.id)) {
      chain.push(cursor);
      const parentId = cursor.parent;
      cursor = parentId == null ? null : byId.get(parentId);
    }
    let depth = cursor ? depths.get(cursor.id) : -1;
    for (let index = chain.length - 1; index >= 0; index -= 1) {
      depth += 1;
      depths.set(chain[index].id, depth);
    }
  }
  const activePath = new Set();
  for (let id = currentId; id != null && byId.has(id); id = byId.get(id).parent) activePath.add(id);
  return { depths, activePath };
}
