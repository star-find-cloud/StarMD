-- Identifiers survive path and text changes. Paths are repository-relative.
-- The digest identifies the exact UTF-8 excerpt. Offsets are local derivatives.
CREATE TABLE wiki_relations (
  relation_id TEXT PRIMARY KEY NOT NULL,
  concept TEXT NOT NULL,
  document_path TEXT NOT NULL,
  excerpt_digest TEXT NOT NULL,
  claim TEXT NOT NULL,
  facet TEXT NOT NULL,
  heading_path TEXT NOT NULL
);

