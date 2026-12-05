-- One row per database. Clones retain the same randomly generated identity.
CREATE TABLE wiki_metadata (
  singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
  library_id TEXT NOT NULL UNIQUE
);
