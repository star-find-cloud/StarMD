-- Durable parent/child identity. A child is a session in the same workspace.
CREATE TABLE session_subagent (
  child_session_id TEXT PRIMARY KEY NOT NULL REFERENCES session(id) ON DELETE CASCADE,
  parent_session_id TEXT NOT NULL REFERENCES session(id) ON DELETE CASCADE,
  CHECK (child_session_id <> parent_session_id)
);
