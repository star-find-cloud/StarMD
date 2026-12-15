-- Pending only. ID is also the eventual message ID. enqueue_sequence is the
-- admission event's sequence, not the visible message's sequence. created_ms
-- is UTC Unix epoch milliseconds. payload is the prepared prompt as JSON.
CREATE TABLE session_inbox (
  id TEXT PRIMARY KEY NOT NULL,
  session_id TEXT NOT NULL REFERENCES session (id) ON DELETE CASCADE,
  type TEXT NOT NULL,
  delivery TEXT NOT NULL,
  enqueue_sequence INTEGER NOT NULL,
  created_ms INTEGER NOT NULL,
  payload TEXT NOT NULL,
  UNIQUE (session_id, enqueue_sequence)
);
