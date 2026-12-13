export function appendAudit(db, action, entityId, meta = {}) {
  const entry = {
    seq: db.audit.length + 1,
    ts: new Date().toISOString(),
    action: String(action),
    entity_id: String(entityId),
    meta: { ...meta }
  };
  db.audit.push(entry);
  return entry;
}

export function queryAudit(db, entityId = '') {
  if (!entityId) return [...db.audit];
  return db.audit.filter((e) => e.entity_id === entityId);
}
