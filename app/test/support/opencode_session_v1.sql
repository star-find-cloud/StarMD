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
  idle_outcome TEXT
);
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
-- Ordered assistant content. Ordinal starts at zero within a message. The
-- optional stream_ordinal identifies a text/reasoning block within a single
-- started_sequence, while call_id identifies a tool call in that step.
-- completed_ms is UTC Unix epoch milliseconds or null for an unclosed part.
-- Data is the JSON content object. Reverting its message cascades to its parts.
CREATE TABLE session_part (
  message_id TEXT NOT NULL REFERENCES session_message (id) ON DELETE CASCADE,
  session_id TEXT NOT NULL REFERENCES session (id) ON DELETE CASCADE,
  ordinal INTEGER NOT NULL,
  type TEXT NOT NULL,
  started_sequence INTEGER NOT NULL,
  stream_ordinal INTEGER,
  call_id TEXT,
  completed_ms INTEGER,
  data TEXT NOT NULL,
  PRIMARY KEY (message_id, ordinal)
);

CREATE INDEX session_part_owner_idx ON session_part (session_id, message_id);
