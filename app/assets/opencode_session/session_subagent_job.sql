-- One delegated prompt per calling tool target. The root turn owns its file
-- changes even when the child is resumed or continues under a different turn.
-- job_id is also the durable child prompt ID. SQL row IDs define queue order.
CREATE TABLE session_subagent_job (
  sequence INTEGER PRIMARY KEY,
  job_id TEXT NOT NULL UNIQUE,
  child_session_id TEXT NOT NULL REFERENCES session_subagent(child_session_id) ON DELETE CASCADE,
  root_session_id TEXT NOT NULL REFERENCES session(id) ON DELETE CASCADE,
  root_turn_id TEXT NOT NULL,
  assistant_id TEXT NOT NULL,
  invocation_id TEXT NOT NULL,
  agent TEXT NOT NULL,
  description TEXT NOT NULL,
  prompt TEXT NOT NULL,
  model TEXT,
  state TEXT NOT NULL CHECK (state IN ('queued', 'running', 'completed', 'failed', 'cancelled')),
  UNIQUE (assistant_id, invocation_id)
);
CREATE INDEX session_subagent_job_child ON session_subagent_job(child_session_id, state, sequence);
CREATE INDEX session_subagent_job_root ON session_subagent_job(root_session_id, root_turn_id, state);
