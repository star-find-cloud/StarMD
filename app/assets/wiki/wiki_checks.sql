-- Optional per-relation assessment, versioned together with its evidence.
CREATE TABLE IF NOT EXISTS wiki_checks (
  relation_id TEXT PRIMARY KEY NOT NULL REFERENCES wiki_relations(relation_id) ON DELETE CASCADE,
  payload TEXT NOT NULL
);
