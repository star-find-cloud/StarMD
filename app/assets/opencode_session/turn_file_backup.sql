-- Private journal for one workspace. Empty turn_id identifies the original
-- state kept while a staged revert is pending, never a conversation turn.
-- before_bytes is NULL only for an absent file; X'' is an existing empty file.
-- before_mode stores the original POSIX permission bits (0..511), not file
-- type or special bits. It is NULL for absent files and Windows.
-- before_name records the actual leaf spelling on Windows, not the spelling
-- that an alias in a tool argument happened to use.
-- A version contains native identity and change time plus a content digest;
-- "missing" denotes an absent file. after_version is NULL until an actual
-- effect is confirmed. attempt_version and attempt_id identify an unsettled
-- action so a process restart does not infer success from intended contents.
-- stage_intent is the opaque identity of a staged chat revert; only a matching
-- committed event may retire its finished records after a process restart.
-- Windows winsqlite3 3.34.1 predates STRICT tables. Check the stored classes
-- after ordinary SQLite affinity instead, keeping existing v1 rows readable.
CREATE TABLE turn_file_backup (
  session_id TEXT NOT NULL CHECK (typeof(session_id) = 'text'),
  turn_id TEXT NOT NULL CHECK (typeof(turn_id) = 'text'),
  path_key TEXT NOT NULL CHECK (typeof(path_key) = 'text'),
  path TEXT NOT NULL CHECK (typeof(path) = 'text'),
  before_version TEXT NOT NULL CHECK (typeof(before_version) = 'text'),
  before_bytes BLOB CHECK (before_bytes IS NULL OR typeof(before_bytes) = 'blob'),
  before_mode INTEGER CHECK (
    before_mode IS NULL OR (typeof(before_mode) = 'integer' AND before_mode BETWEEN 0 AND 511)
  ),
  before_name TEXT CHECK (before_name IS NULL OR typeof(before_name) = 'text'),
  after_version TEXT CHECK (after_version IS NULL OR typeof(after_version) = 'text'),
  attempt_version TEXT CHECK (attempt_version IS NULL OR typeof(attempt_version) = 'text'),
  attempt_id TEXT CHECK (attempt_id IS NULL OR typeof(attempt_id) = 'text'),
  stage_intent TEXT CHECK (stage_intent IS NULL OR typeof(stage_intent) = 'text'),
  PRIMARY KEY (session_id, turn_id, path_key),
  CHECK ((before_bytes IS NULL) = (before_version = 'missing')),
  CHECK (before_bytes IS NOT NULL OR (before_mode IS NULL AND before_name IS NULL)),
  CHECK ((attempt_id IS NULL) = (attempt_version IS NULL)),
  CHECK (turn_id = '' OR stage_intent IS NULL)
);
CREATE INDEX turn_file_backup_path_key ON turn_file_backup(path_key);
