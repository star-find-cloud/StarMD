-- Explicitly saved tool allows only. The opaque workspace identity and the
-- action/resource policy key are jointly unique and non-null. Once replies,
-- pending prompts and editor selection capabilities are not stored here.
CREATE TABLE session_permission (
  workspace_id TEXT NOT NULL,
  action TEXT NOT NULL,
  resource TEXT NOT NULL,
  PRIMARY KEY (workspace_id, action, resource)
) WITHOUT ROWID;
