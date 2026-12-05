-- Each row is one indivisible business transaction. The second parent records
-- the other accepted history after review. Parent rows are immutable.
CREATE TABLE wiki_revisions (
  revision_id TEXT PRIMARY KEY NOT NULL,
  first_parent TEXT REFERENCES wiki_revisions(revision_id) ON DELETE RESTRICT,
  second_parent TEXT REFERENCES wiki_revisions(revision_id) ON DELETE RESTRICT,
  changes TEXT NOT NULL,
  nonce TEXT NOT NULL
);
