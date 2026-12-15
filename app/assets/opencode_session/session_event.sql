-- Per-session durable log; sequence starts at zero and is never reused.
-- event_id is globally unique and supplies the ID of derived messages.
-- created_ms is UTC Unix epoch milliseconds. data is the event's JSON payload.
-- Keep reverted events; only the projections are truncated.
CREATE TABLE session_event (
  session_id TEXT NOT NULL REFERENCES session (id) ON DELETE CASCADE,
  sequence INTEGER NOT NULL,
  event_id TEXT NOT NULL UNIQUE,
  type TEXT NOT NULL,
  created_ms INTEGER NOT NULL,
  data TEXT NOT NULL,
  PRIMARY KEY (session_id, sequence)
);
