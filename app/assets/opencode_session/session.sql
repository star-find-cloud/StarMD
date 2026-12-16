-- Private chat projection. ID is the primary key. workspace_id is an opaque
-- StarMD workspace identity, not a filesystem path or an access grant.
-- revert_message_id is null unless a revert is staged. Time fields are UTC
-- Unix epoch milliseconds. time_suspended is a durable claim or null, never
-- proof of a live owner. idle_outcome is null before any surviving terminal.
CREATE TABLE session (
  id TEXT PRIMARY KEY NOT NULL,
  workspace_id TEXT NOT NULL,
  revert_message_id TEXT,
  time_busy INTEGER,
  time_idle INTEGER,
  time_suspended INTEGER,
  resume_attempts INTEGER NOT NULL DEFAULT 0,
  idle_outcome TEXT
);
