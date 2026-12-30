-- Notes API schema for Postgres 16. Load once into an empty database.

CREATE TABLE users (
    id            bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    username      text        NOT NULL UNIQUE
                  CHECK (username ~ '^[A-Za-z0-9_]{3,32}$'),
    password_hash text        NOT NULL,
    note_count    bigint      NOT NULL DEFAULT 0 CHECK (note_count >= 0),
    created_at    timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE tokens (
    token_hash text        PRIMARY KEY CHECK (token_hash ~ '^[0-9a-f]{64}$'),
    user_id    bigint      NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    expires_at timestamptz NOT NULL
);

CREATE TABLE notes (
    id         bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    user_id    bigint      NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    title      text        NOT NULL CHECK (octet_length(title) BETWEEN 1 AND 200),
    body       text        CHECK (octet_length(body) <= 10000),
    created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX notes_owner_id ON notes (user_id, id);

CREATE TABLE note_creation_keys (
    user_id      bigint NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    request_key  text   NOT NULL CHECK (request_key ~ '^[A-Za-z0-9_.:~-]{1,128}$'),
    request_hash text   NOT NULL CHECK (request_hash ~ '^[0-9a-f]{64}$'),
    note_id      bigint REFERENCES notes (id) ON DELETE SET NULL,
    PRIMARY KEY (user_id, request_key)
);

CREATE INDEX note_creation_keys_note_id ON note_creation_keys (note_id) WHERE note_id IS NOT NULL;
