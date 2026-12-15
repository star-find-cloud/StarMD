-- Transcript projection. ID is globally unique. sequence and created_ms are
-- those of the projecting event (not admission), except assistant created_ms
-- records request dispatch. Timestamps are UTC Unix epoch milliseconds.
-- assistant_started_sequence binds the current step publisher, null for
-- non-assistants. Step retries may change it without moving message sequence.
-- payload is the projected message body as JSON.
CREATE TABLE session_message (
  id TEXT PRIMARY KEY NOT NULL,
  session_id TEXT NOT NULL REFERENCES session (id) ON DELETE CASCADE,
  type TEXT NOT NULL,
  sequence INTEGER NOT NULL,
  created_ms INTEGER NOT NULL,
  payload TEXT NOT NULL,
  assistant_started_sequence INTEGER,
  UNIQUE (session_id, sequence)
);
