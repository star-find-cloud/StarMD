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
