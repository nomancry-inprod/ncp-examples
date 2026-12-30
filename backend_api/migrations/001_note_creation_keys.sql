-- Apply once to an existing Notes API database. New databases use schema.sql.
BEGIN;

CREATE TABLE note_creation_keys (
    user_id      bigint NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    request_key  text   NOT NULL CHECK (request_key ~ '^[A-Za-z0-9_.:~-]{1,128}$'),
    request_hash text   NOT NULL CHECK (request_hash ~ '^[0-9a-f]{64}$'),
    note_id      bigint REFERENCES notes (id) ON DELETE SET NULL,
    PRIMARY KEY (user_id, request_key)
);

CREATE INDEX note_creation_keys_note_id ON note_creation_keys (note_id) WHERE note_id IS NOT NULL;

COMMIT;
