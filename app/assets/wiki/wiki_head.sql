-- A database has exactly one current transaction after migration.
CREATE TABLE wiki_head (
  singleton INTEGER PRIMARY KEY CHECK(singleton=1),
  revision_id TEXT NOT NULL REFERENCES wiki_revisions(revision_id) ON DELETE RESTRICT
);
