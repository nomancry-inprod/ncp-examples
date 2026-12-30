mod server

// The notes API of SPEC.md: login, notes in PostgreSQL, many requests at once.
//
//   examples/backend_api/run.sh nc
//
// Values from the client reach the database as parameters only.
import http_server

struct App {
    db: i64,
    ttl: i64,
    memory_kib: u32,
    passes: u32,
    // Checked when the user is unknown, so that both cases cost the same.
    decoy: str,
}

#[derive(Json)]
struct Credentials {
    username: str,
    password: str,
}

#[derive(Json)]
struct NoteIn {
    title: str,
    body: opt[str],
}

#[derive(Json)]
struct TitleIn {
    title: str,
}

#[derive(Json, Row)]
struct Note {
    id: i64,
    title: str,
    body: opt[str],
    created_at: i64,
}

#[derive(Row)]
struct NoteCreationKey {
    request_hash: str,
    id: opt[i64],
}

#[derive(Json)]
struct NotePage {
    notes: vec[Note],
    next_after: opt[i64],
    total: i64,
}

#[derive(Json, Row)]
struct NewUser {
    id: i64,
    username: str,
}

#[derive(Row)]
struct Account {
    id: i64,
    password_hash: str,
}

#[derive(Json, Row)]
struct Session {
    token: str,
    expires_at: i64,
}

#[derive(Row)]
struct Caller {
    user_id: i64,
}

#[derive(Row)]
struct Total {
    total: i64,
}

#[derive(Json)]
struct Problem {
    code: str,
    message: str,
}

#[derive(Json)]
struct ProblemBody {
    error: Problem,
}

fn fail(status: i64, code: str, message: str) -> Response {
    return json_response(status, ProblemBody_to_json(ProblemBody { error: Problem { code: code, message: message } }))
}

// The reason goes to the log, never to the client.
fn broken(why: str) -> Response
    uses [IO]
{
    print(f"database: {why}")
    return fail(500, "internal", "something went wrong")
}

// ---- text helpers ----
fn hex_value(c: str) -> i64 {
    let digits = "0123456789abcdef"
    for i in 0..16 {
        if str_eq(str_slice(digits, i, i + 1), c) {
            return i
        }
    }
    return -1
}

fn hex16(b: bytes[16]) -> str {
    let digits = "0123456789abcdef"
    let mut parts: vec[str] = []
    for x in b {
        let n = x as i64
        parts.push(str_slice(digits, n / 16, n / 16 + 1))
        parts.push(str_slice(digits, n % 16, n % 16 + 1))
    }
    return str_join(parts, "")
}

fn salt_from_hex(text: str) -> opt[bytes[16]] {
    let mut out: bytes[16] = bytes_zero()
    if str_len(text) != 32 {
        return None
    }
    for i in 0..16 {
        let hi = hex_value(str_slice(text, 2 * i, 2 * i + 1))
        let lo = hex_value(str_slice(text, 2 * i + 1, 2 * i + 2))
        if hi < 0 || lo < 0 {
            return None
        }
        out.set(i, (hi * 16 + lo) as u8)
    }
    return Some(out)
}

fn only(text: str, allowed: str) -> bool {
    for i in 0..str_len(text) {
        if !str_contains(allowed, str_slice(text, i, i + 1)) {
            return false
        }
    }
    return true
}

// Decimal digits that fit in an i64. `strict` also refuses 0 and leading zeros.
fn digits_to_i64(text: str, strict: bool) -> opt[i64] {
    if str_len(text) == 0 || !only(text, "0123456789") {
        return None
    }
    if strict && str_starts_with(text, "0") {
        return None
    }
    let mut start = 0
    while start < str_len(text) - 1 && str_eq(str_slice(text, start, start + 1), "0") {
        start += 1
    }
    match json_parse_i64(str_slice(text, start, str_len(text))) {
        Ok(n) => return Some(n),
        Err(_) => return None,
    }
}

fn query_value(query: str, name: str) -> opt[str] {
    let prefix = str_concat(name, "=")
    for part in str_split(query, "&") {
        if str_starts_with(part, prefix) {
            return Some(str_slice(part, str_len(prefix), str_len(part)))
        }
        if str_eq(part, name) {
            return Some("")
        }
    }
    return None
}

// ---- passwords and tokens ----
fn kdf_hex(password: secret[str], salt: bytes[16], memory_kib: u32, passes: u32) -> str {
    // The hash is what the database stores.
    return crypto_bytes_to_hex(declassify(crypto_argon2id(password, salt, memory_kib, passes)))
}

fn hash_password(password: secret[str], memory_kib: u32, passes: u32) -> str
    uses [Crypto.Rng]
{
    let salt: bytes[16] = csprng_bytes()
    let hash = kdf_hex(password, salt, memory_kib, passes)
    let salt_hex = hex16(salt)
    return f"argon2id${memory_kib}${passes}${salt_hex}${hash}"
}

fn password_matches(password: secret[str], stored: str) -> bool {
    let parts = str_split(stored, "$")
    if parts.len() != 5 || !str_eq(parts[0], "argon2id") {
        return false
    }
    let memory_kib = json_parse_i64(parts[1]).unwrap_or(0)
    let passes = json_parse_i64(parts[2]).unwrap_or(0)
    if memory_kib < 8 || memory_kib > 1048576 || passes < 1 || passes > 100 {
        return false
    }
    match salt_from_hex(parts[3]) {
        Some(salt) => return ct_eq(kdf_hex(password, salt, memory_kib as u32, passes as u32), parts[4]),
        None => return false,
    }
}

fn token_hash(token: str) -> str {
    return crypto_bytes_to_hex(crypto_blake2b(token))
}

// Some(user id) for a live token.
fn caller(app: App, req: Request) -> res[opt[i64], str]
    uses [Net]
{
    match request_header(req, "authorization") {
        Some(value) => {
            let text = trust(value)
            if str_len(text) != 71 || !str_starts_with(text, "Bearer ") {
                return Ok(None)
            }
            let token = str_slice(text, 7, 71)
            if !only(token, "0123456789abcdef") {
                return Ok(None)
            }
            let found = pg_exec(app.db, "select user_id from tokens where token_hash = $1 and expires_at > now()", [pg_text(token_hash(token))])?
            if found.rows.len() == 0 {
                return Ok(None)
            }
            let who = Caller_from_row(found.rows[0])?
            return Ok(Some(who.user_id))
        }
        None => return Ok(None),
    }
}

// ---- handlers ----
fn health(app: App) -> Response
    uses [Net]
{
    match pg_exec(app.db, "select 1", []) {
        Ok(_) => return json_response(200, "{\"status\":\"ok\"}"),
        Err(_) => return fail(503, "unavailable", "the database does not answer"),
    }
}

fn body_error(body: str) -> Response {
    if !json_is_valid(body) {
        return fail(400, "invalid_json", "the body is not valid JSON")
    }
    return fail(400, "invalid_input", "a field is missing or has the wrong type")
}

fn signup(app: App, body: str) -> res[Response, str]
    uses [Net, Crypto.Rng]
{
    match Credentials_from_json(body) {
        Ok(c) => {
            let n = str_len(c.username)
            if n < 3 || n > 32 || !only(c.username, "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_") {
                return Ok(fail(400, "invalid_input", "username must be 3 to 32 letters, digits or _"))
            }
            let m = str_len(c.password)
            if m < 8 || m > 128 {
                return Ok(fail(400, "invalid_input", "password must be 8 to 128 bytes"))
            }
            let hash = hash_password(secret(c.password), app.memory_kib, app.passes)
            let made = pg_exec(app.db, "insert into users (username, password_hash) values ($1, $2) on conflict (username) do nothing returning id, username", [pg_text(c.username), pg_text(hash)])?
            if made.rows.len() == 0 {
                return Ok(fail(409, "username_taken", "that username is taken"))
            }
            return Ok(json_response(201, NewUser_to_json(NewUser_from_row(made.rows[0])?)))
        }
        Err(_) => return Ok(body_error(body)),
    }
}

fn login(app: App, body: str) -> res[Response, str]
    uses [Net, Crypto.Rng]
{
    match Credentials_from_json(body) {
        Ok(c) => {
            let found = pg_exec(app.db, "select id, password_hash from users where username = $1", [pg_text(c.username)])?
            let mut user = Account { id: 0, password_hash: app.decoy }
            if found.rows.len() == 1 {
                user = Account_from_row(found.rows[0])?
            }
            if !password_matches(secret(c.password), user.password_hash) || user.id == 0 {
                return Ok(fail(401, "invalid_credentials", "wrong username or password"))
            }
            let random: bytes[32] = csprng_bytes()
            let token = crypto_bytes_to_hex(random)
            let made = pg_exec(app.db, "insert into tokens (token_hash, user_id, expires_at) values ($1, $2, now() + make_interval(secs => $3::int8)) returning $4::text as token, extract(epoch from expires_at)::int8 as expires_at", [pg_text(token_hash(token)), pg_int(user.id), pg_int(app.ttl), pg_text(token)])?
            return Ok(json_response(200, Session_to_json(Session_from_row(made.rows[0])?)))
        }
        Err(_) => return Ok(body_error(body)),
    }
}

fn list_notes(app: App, user: i64, query: str) -> res[Response, str]
    uses [Net]
{
    let limit = digits_to_i64(query_value(query, "limit").unwrap_or("20"), false).unwrap_or(0)
    let after = digits_to_i64(query_value(query, "after").unwrap_or("0"), false).unwrap_or(-1)
    if limit < 1 || limit > 100 || after < 0 {
        return Ok(fail(400, "invalid_input", "bad limit or after"))
    }
    let found = pg_exec(app.db, "select id, title, body, extract(epoch from created_at)::int8 as created_at from notes where user_id = $1 and id > $2 order by id limit $3", [pg_int(user), pg_int(after), pg_int(limit + 1)])?
    let count = pg_exec(app.db, "select note_count as total from users where id = $1", [pg_int(user)])?
    if count.rows.len() == 0 {
        return Err("user is gone")
    }
    let mut notes: vec[Note] = []
    for row in found.rows {
        if notes.len() < limit {
            notes.push(Note_from_row(row)?)
        }
    }
    let mut next: opt[i64] = None
    if found.rows.len() > limit {
        next = Some(notes[limit - 1].id)
    }
    let total = Total_from_row(count.rows[0])?
    return Ok(json_response(200, NotePage_to_json(NotePage { notes: notes, next_after: next, total: total.total })))
}

// A missing `body` means null, but a derived decoder wants every field.
fn read_note(text: str) -> res[NoteIn, str] {
    if json_has_key(text, "body") {
        return NoteIn_from_json(text)
    }
    let t = TitleIn_from_json(text)?
    return Ok(NoteIn { title: t.title, body: None })
}

fn insert_note(conn: i64, user: i64, note: NoteIn) -> res[Note, str]
    uses [Net]
{
    pg_exec(conn, "update users set note_count = note_count + 1 where id = $1", [pg_int(user)])?
    let mut text = pg_null()
    match note.body {
        Some(b) => {
            text = pg_text(b)
        }
        None => {
        }
    }
    let made = pg_exec(conn, "insert into notes (user_id, title, body) values ($1, $2, $3) returning id, title, body, extract(epoch from created_at)::int8 as created_at", [pg_int(user), pg_text(note.title), text])?
    return Note_from_row(made.rows[0])
}

fn note_creation_key(req: Request) -> res[opt[str], str] {
    let mut key: opt[str] = None
    for header in req.headers {
        if str_eq(trust(header.name), "idempotency-key") {
            let value = trust(header.value)
            if key.is_some() || str_len(value) < 1 || str_len(value) > 128 || !only(value, "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.:~") {
                return Err("expected one Idempotency-Key of 1 to 128 allowed ASCII characters")
            }
            key = Some(value)
        }
    }
    return Ok(key)
}

fn write_note_with_key(conn: i64, user: i64, note: NoteIn, key: str) -> res[Response, str]
    uses [Net]
{
    // The same owner row also serializes note_count updates. Read the key
    // after acquiring that lock, in a separate statement.
    let owner = pg_exec(conn, "select id from users where id = $1 for no key update", [pg_int(user)])?
    if owner.rows.len() != 1 {
        return Err("user is gone")
    }
    let fingerprint = crypto_bytes_to_hex(crypto_blake2b(NoteIn_to_json(note)))
    let saved = pg_exec(conn, "select k.request_hash, n.id, n.title, n.body, extract(epoch from n.created_at)::int8 as created_at from note_creation_keys k left join notes n on n.id = k.note_id and n.user_id = k.user_id where k.user_id = $1 and k.request_key = $2", [pg_int(user), pg_text(key)])?
    if saved.rows.len() != 0 {
        let prior = NoteCreationKey_from_row(saved.rows[0])?
        if !str_eq(prior.request_hash, fingerprint) {
            return Ok(fail(409, "idempotency_conflict", "that Idempotency-Key was used for a different note"))
        }
        if prior.id.is_none() {
            return Ok(fail(404, "not_found", "no such note"))
        }
        return Ok(json_response(201, Note_to_json(Note_from_row(saved.rows[0])?)))
    }
    let made = insert_note(conn, user, note)?
    pg_exec(conn, "insert into note_creation_keys (user_id, request_key, request_hash, note_id) values ($1, $2, $3, $4)", [pg_int(user), pg_text(key), pg_text(fingerprint), pg_int(made.id)])?
    return Ok(json_response(201, Note_to_json(made)))
}

fn save_note(conn: i64, user: i64, note: NoteIn, key: opt[str]) -> res[Response, str]
    uses [Net]
{
    pg_begin(conn)?
    match key {
        Some(value) => {
            let reply = write_note_with_key(conn, user, note, value)?
            pg_commit(conn)?
            return Ok(reply)
        }
        None => {
            let made = insert_note(conn, user, note)?
            pg_commit(conn)?
            return Ok(json_response(201, Note_to_json(made)))
        }
    }
}

fn create_note(app: App, user: i64, req: Request) -> res[Response, str]
    uses [Net]
{
    let body = trust(req.body)
    match read_note(body) {
        Ok(note) => {
            let n = str_len(note.title)
            if n < 1 || n > 200 || str_len(note.body.unwrap_or("")) > 10000 {
                return Ok(fail(400, "invalid_input", "title or body has the wrong length"))
            }
            match note_creation_key(req) {
                Ok(key) => {
                    let conn = pg_acquire(app.db)?
                    let reply = save_note(conn, user, note, key)
                    // Releases the connection and rolls back on an early error.
                    pg_release(conn)
                    return reply
                }
                Err(message) => return Ok(fail(400, "invalid_input", message)),
            }
        }
        Err(_) => return Ok(body_error(body)),
    }
}

fn get_note(app: App, user: i64, id: i64) -> res[Response, str]
    uses [Net]
{
    let found = pg_exec(app.db, "select id, title, body, extract(epoch from created_at)::int8 as created_at from notes where id = $1 and user_id = $2", [pg_int(id), pg_int(user)])?
    if found.rows.len() == 0 {
        return Ok(fail(404, "not_found", "no such note"))
    }
    return Ok(json_response(200, Note_to_json(Note_from_row(found.rows[0])?)))
}

fn remove_note(conn: i64, user: i64, id: i64) -> res[bool, str]
    uses [Net]
{
    pg_begin(conn)?
    let gone = pg_exec(conn, "delete from notes where id = $1 and user_id = $2", [pg_int(id), pg_int(user)])?
    if gone.affected == 0 {
        return Ok(false)
    }
    pg_exec(conn, "update users set note_count = note_count - 1 where id = $1", [pg_int(user)])?
    return pg_commit(conn)
}

fn delete_note(app: App, user: i64, id: i64) -> res[Response, str]
    uses [Net]
{
    let conn = pg_acquire(app.db)?
    let gone = remove_note(conn, user, id)
    pg_release(conn)
    if gone? {
        return Ok(respond(204, "application/json", ""))
    }
    return Ok(fail(404, "not_found", "no such note"))
}

// Routes with no success status are served but omitted from the OpenAPI document.
struct NotesRouteSpec {
    method: str,
    path: str,
    operation_id: str,
    authenticated: bool,
    id_param: str,
    parameters: vec[str],
    body_schema: str,
    success_status: str,
    success_schema: str,
    error_statuses: vec[str],
}

fn notes_route_specs() -> vec[NotesRouteSpec] {
    let item_id = "id"
    let item_path = f"/notes/:{item_id}"
    let paging = [
        "{\"name\":\"limit\",\"in\":\"query\",\"schema\":{\"type\":\"integer\",\"minimum\":1,\"maximum\":100,\"default\":20}}",
        "{\"name\":\"after\",\"in\":\"query\",\"schema\":{\"type\":\"integer\",\"format\":\"int64\",\"minimum\":0,\"maximum\":9223372036854775807,\"default\":0}}",
    ]
    let idempotency = [
        "{\"name\":\"Idempotency-Key\",\"in\":\"header\",\"description\":\"Send one key per request. A retry with the same key and content returns the original note; different content returns 409, and a deleted original returns 404.\",\"schema\":{\"type\":\"string\",\"minLength\":1,\"maxLength\":128,\"pattern\":\"^[A-Za-z0-9_.:~-]+$\"}}",
    ]
    return [
        NotesRouteSpec { method: "GET", path: "/healthz", operation_id: "getHealth", authenticated: false, id_param: "",
            parameters: [], body_schema: "", success_status: "200", success_schema: "Health", error_statuses: ["503"] },
        NotesRouteSpec { method: "POST", path: "/signup", operation_id: "signup", authenticated: false, id_param: "",
            parameters: [], body_schema: "Signup", success_status: "201", success_schema: "NewUser", error_statuses: ["400", "409", "413", "500"] },
        NotesRouteSpec { method: "POST", path: "/login", operation_id: "login", authenticated: false, id_param: "",
            parameters: [], body_schema: "Credentials", success_status: "200", success_schema: "Session", error_statuses: ["400", "401", "413", "500"] },
        NotesRouteSpec { method: "GET", path: "/notes", operation_id: "listNotes", authenticated: true, id_param: "",
            parameters: paging, body_schema: "", success_status: "200", success_schema: "NotePage", error_statuses: ["400", "401", "500"] },
        NotesRouteSpec { method: "POST", path: "/notes", operation_id: "createNote", authenticated: true, id_param: "",
            parameters: idempotency, body_schema: "NoteIn", success_status: "201", success_schema: "Note", error_statuses: ["400", "401", "404", "409", "413", "500"] },
        NotesRouteSpec { method: "GET", path: item_path, operation_id: "getNote", authenticated: true, id_param: item_id,
            parameters: [], body_schema: "", success_status: "200", success_schema: "Note", error_statuses: ["401", "404", "500"] },
        NotesRouteSpec { method: "DELETE", path: item_path, operation_id: "deleteNote", authenticated: true, id_param: item_id,
            parameters: [], body_schema: "", success_status: "204", success_schema: "", error_statuses: ["401", "404", "500"] },
        NotesRouteSpec { method: "GET", path: "/openapi.json", operation_id: "getOpenApi", authenticated: false, id_param: "",
            parameters: [], body_schema: "", success_status: "", success_schema: "", error_statuses: [] },
    ]
}

struct NotesRoute {
    spec: NotesRouteSpec,
    id: i64,
}

fn resolve_notes_route(req: Request) -> res[NotesRoute, Response] {
    let specs = notes_route_specs()
    let mut table: vec[str] = []
    for spec in specs {
        table.push(f"{spec.method} {spec.path}")
    }
    let hit = route(req, table)
    if hit.index == -1 {
        return Err(fail(404, "not_found", "no such path"))
    }
    // On 405 the router only returns Allow. Match with one allowed method to
    // recover the route and validate its path parameter before reporting 405.
    let mut path_hit = hit
    if hit.index == -2 {
        let probe = Request { method: untrusted(str_split(hit.allow, ",")[0]), path: req.path, query: req.query, headers: req.headers, body: req.body }
        path_hit = route(probe, table)
    }
    let spec = specs[path_hit.index]
    let mut id = 0
    if str_len(spec.id_param) > 0 {
        match path_param(path_hit, spec.id_param) {
            Some(value) => { id = digits_to_i64(trust(value), true).unwrap_or(0) }
            None => {}
        }
        if id == 0 {
            return Err(fail(404, "not_found", "no such path"))
        }
    }
    if hit.index == -2 {
        return Err(with_header(fail(405, "method_not_allowed", "wrong method for this path"), "Allow", hit.allow))
    }
    return Ok(NotesRoute { spec: spec, id: id })
}

fn method_lower(method: str) -> str {
    if str_eq(method, "GET") { return "get" }
    if str_eq(method, "POST") { return "post" }
    if str_eq(method, "DELETE") { return "delete" }
    return method
}

fn openapi_components() -> str {
    let schemas = json_object_build(
        ["Health", "Credentials", "Signup", "NewUser", "Session", "NoteIn", "Note", "NotePage", "Problem"],
        [
            "{\"type\":\"object\",\"required\":[\"status\"],\"properties\":{\"status\":{\"const\":\"ok\"}}}",
            "{\"type\":\"object\",\"required\":[\"username\",\"password\"],\"properties\":{\"username\":{\"type\":\"string\"},\"password\":{\"type\":\"string\",\"writeOnly\":true}}}",
            "{\"allOf\":[{\"$ref\":\"#/components/schemas/Credentials\"}],\"properties\":{\"username\":{\"minLength\":3,\"maxLength\":32,\"pattern\":\"^[A-Za-z0-9_]+$\"},\"password\":{\"description\":\"8 to 128 UTF-8 bytes.\",\"maxLength\":128}}}",
            "{\"type\":\"object\",\"required\":[\"id\",\"username\"],\"properties\":{\"id\":{\"type\":\"integer\",\"format\":\"int64\",\"minimum\":1},\"username\":{\"type\":\"string\"}}}",
            "{\"type\":\"object\",\"required\":[\"token\",\"expires_at\"],\"properties\":{\"token\":{\"type\":\"string\",\"pattern\":\"^[0-9a-f]{64}$\"},\"expires_at\":{\"type\":\"integer\",\"format\":\"int64\",\"description\":\"Unix seconds.\"}}}",
            "{\"type\":\"object\",\"required\":[\"title\"],\"properties\":{\"title\":{\"type\":\"string\",\"description\":\"1 to 200 UTF-8 bytes.\",\"minLength\":1,\"maxLength\":200},\"body\":{\"type\":[\"string\",\"null\"],\"description\":\"At most 10000 UTF-8 bytes. Omission is equivalent to null.\",\"maxLength\":10000}}}",
            "{\"type\":\"object\",\"required\":[\"id\",\"title\",\"body\",\"created_at\"],\"properties\":{\"id\":{\"type\":\"integer\",\"format\":\"int64\",\"minimum\":1},\"title\":{\"type\":\"string\"},\"body\":{\"type\":[\"string\",\"null\"]},\"created_at\":{\"type\":\"integer\",\"format\":\"int64\",\"description\":\"Unix seconds.\"}}}",
            "{\"type\":\"object\",\"required\":[\"notes\",\"next_after\",\"total\"],\"properties\":{\"notes\":{\"type\":\"array\",\"items\":{\"$ref\":\"#/components/schemas/Note\"}},\"next_after\":{\"type\":[\"integer\",\"null\"],\"format\":\"int64\",\"minimum\":1},\"total\":{\"type\":\"integer\",\"format\":\"int64\",\"minimum\":0}}}",
            "{\"type\":\"object\",\"required\":[\"error\"],\"properties\":{\"error\":{\"type\":\"object\",\"required\":[\"code\",\"message\"],\"properties\":{\"code\":{\"type\":\"string\"},\"message\":{\"type\":\"string\"}}}}}",
        ])
    return json_object_build(["securitySchemes", "schemas"],
        ["{\"bearerAuth\":{\"type\":\"http\",\"scheme\":\"bearer\"}}", schemas])
}

fn openapi_content(schema: str) -> str {
    let reference = json_object_build(["$ref"], [json_quote(f"#/components/schemas/{schema}")])
    return json_object_build(["application/json"], [json_object_build(["schema"], [reference])])
}

fn openapi_responses(spec: NotesRouteSpec) -> str {
    let mut statuses = [spec.success_status]
    let mut responses: vec[str] = []
    if str_len(spec.success_schema) > 0 {
        responses.push(json_object_build(["description", "content"],
            [json_quote(spec.success_schema), openapi_content(spec.success_schema)]))
    } else {
        responses.push("{\"description\":\"Deleted\"}")
    }
    let problem = openapi_content("Problem")
    for status in spec.error_statuses {
        statuses.push(status)
        let mut description = "Internal error"
        if str_eq(status, "400") { description = "Invalid input" }
        if str_eq(status, "401") { description = "Missing or invalid credentials" }
        if str_eq(status, "404") { description = "Note or path not found" }
        if str_eq(status, "409") { description = "Request conflicts with existing data" }
        if str_eq(status, "503") { description = "Database unavailable" }
        if str_eq(status, "413") {
            responses.push("{\"description\":\"Request body too large\",\"content\":{\"text/plain\":{\"schema\":{\"type\":\"string\"}}}}")
        } else if str_eq(status, "401") && spec.authenticated {
            responses.push(json_object_build(["description", "content", "headers"], [json_quote(description), problem,
                "{\"WWW-Authenticate\":{\"schema\":{\"type\":\"string\",\"const\":\"Bearer\"}}}"]))
        } else {
            responses.push(json_object_build(["description", "content"], [json_quote(description), problem]))
        }
    }
    return json_object_build(statuses, responses)
}

fn openapi_operation(spec: NotesRouteSpec) -> str {
    let mut keys = ["operationId", "responses"]
    let mut values = [json_quote(spec.operation_id), openapi_responses(spec)]
    if spec.authenticated {
        keys.push("security")
        values.push("[{\"bearerAuth\":[]}]")
    }
    let mut parameters = spec.parameters
    if str_len(spec.id_param) > 0 {
        parameters.push(json_object_build(["name", "in", "required", "schema"],
            [json_quote(spec.id_param), "\"path\"", "true", "{\"type\":\"integer\",\"format\":\"int64\",\"minimum\":1,\"maximum\":9223372036854775807}"]))
    }
    if parameters.len() > 0 {
        keys.push("parameters")
        values.push(json_array_build(parameters))
    }
    if str_len(spec.body_schema) > 0 {
        keys.push("requestBody")
        values.push(json_object_build(["required", "content"], ["true", openapi_content(spec.body_schema)]))
    }
    return json_object_build(keys, values)
}

fn notes_openapi() -> Response {
    let specs = notes_route_specs()
    let mut paths: vec[str] = []
    let mut items: vec[str] = []
    for entry in specs {
        if str_len(entry.success_status) == 0 { continue }
        let mut path = entry.path
        if str_len(entry.id_param) > 0 {
            path = str_replace(path, f":{entry.id_param}", str_join(["{", entry.id_param, "}"], ""))
        }
        let mut seen = false
        for prior in paths {
            if str_eq(prior, path) { seen = true }
        }
        if seen { continue }
        let mut methods: vec[str] = []
        let mut operations: vec[str] = []
        for spec in specs {
            if str_eq(spec.path, entry.path) && str_len(spec.success_status) > 0 {
                methods.push(method_lower(spec.method))
                operations.push(openapi_operation(spec))
            }
        }
        paths.push(path)
        items.push(json_object_build(methods, operations))
    }
    let document = json_object_build(["openapi", "info", "components", "paths"],
        ["\"3.1.0\"", "{\"title\":\"Notes API\",\"version\":\"1.0.0\"}",
            openapi_components(), json_object_build(paths, items)])
    return json_response(200, document)
}

fn answer(app: App, req: Request) -> res[Response, str]
    uses [Net, Crypto.Rng]
{
    match resolve_notes_route(req) {
        Ok(found) => return answer_route(app, req, found),
        Err(resp) => return Ok(resp),
    }
}

fn answer_route(app: App, req: Request, matched: NotesRoute) -> res[Response, str]
    uses [Net, Crypto.Rng]
{
    let spec = matched.spec
    if str_eq(spec.operation_id, "getOpenApi") {
        return Ok(notes_openapi())
    }
    if str_eq(spec.operation_id, "getHealth") {
        return Ok(health(app))
    }
    if str_eq(spec.operation_id, "signup") {
        return signup(app, trust(req.body))
    }
    if str_eq(spec.operation_id, "login") {
        return login(app, trust(req.body))
    }
    if !spec.authenticated {
        return Ok(fail(404, "not_found", "no such path"))
    }
    match caller(app, req)? {
        Some(user) => {
            if str_eq(spec.operation_id, "listNotes") {
                return list_notes(app, user, trust(req.query))
            }
            if str_eq(spec.operation_id, "createNote") {
                return create_note(app, user, req)
            }
            if str_eq(spec.operation_id, "getNote") {
                return get_note(app, user, matched.id)
            }
            if str_eq(spec.operation_id, "deleteNote") {
                return delete_note(app, user, matched.id)
            }
            return Ok(fail(404, "not_found", "no such path"))
        }
        None => return Ok(with_header(fail(401, "unauthorized", "a valid token is required"), "WWW-Authenticate", "Bearer")),
    }
}

fn handle(app: App, req: Request) -> Response
    uses [Net, Crypto.Rng, IO]
{
    match answer(app, req) {
        Ok(resp) => return resp,
        Err(why) => return broken(why),
    }
}

// ---- start ----
fn number(name: str, fallback: i64) -> i64
    uses [Env]
{
    return json_parse_i64(env_get(name).unwrap_or("")).unwrap_or(fallback)
}

fn text(name: str) -> str
    uses [Env]
{
    return env_get(name).unwrap_or("")
}

fn main()
    uses [Net, Net.Listen, IO, Env, Crypto.Rng]
{
    let size = number("DB_POOL_SIZE", 16)
    match pg_pool(text("PGHOST"), number("PGPORT", 5432), text("PGUSER"), text("PGDATABASE"), secret(text("PGPASSWORD")), f"max={size}") {
        Ok(db) => {
            let memory_kib = number("ARGON2_MEMORY_KIB", 19456) as u32
            let passes = number("ARGON2_PASSES", 2) as u32
            let app = App { db: db, ttl: number("TOKEN_TTL_SECONDS", 3600), memory_kib: memory_kib, passes: passes, decoy: hash_password(secret("no such user"), memory_kib, passes) }
            match httpd_listen("127.0.0.1", number("PORT", 8080)) {
                Ok(server) => {
                    let mut config = server_config()
                    config.workers = size
                    config.max_body_bytes = 65536
                    config.max_requests_per_connection = 1000000000
                    print(f"listening on http://127.0.0.1:{httpd_port(server)}")
                    let served = httpd_serve(server, config, fn(req: Request) -> Response uses [Net, Crypto.Rng, IO] {
    return handle(app, req)
})
                    match served {
                        Ok(n) => print(f"served {n} requests"),
                        Err(e) => print(e),
                    }
                }
                Err(e) => print(e),
            }
            pg_pool_close(db)
        }
        Err(e) => print(e),
    }
}

fn notes_test_request(method: str, path: str) -> Request {
    return Request { method: untrusted(method), path: untrusted(path), query: untrusted(""), headers: [], body: untrusted("") }
}

fn test_note_detail_route_accepts_max_id() -> bool {
    match resolve_notes_route(notes_test_request("GET", "/notes/9223372036854775807")) {
        Ok(found) => return found.id == 9223372036854775807,
        Err(_) => return false,
    }
}

fn test_note_detail_bad_id_precedes_method_error() -> bool {
    for path in ["/notes/0", "/notes/01", "/notes/-1", "/notes/9223372036854775808", "/notes/1/"] {
        match resolve_notes_route(notes_test_request("PUT", path)) {
            Ok(_) => return false,
            Err(resp) => {
                if resp.status != 404 {
                    return false
                }
            }
        }
    }
    return true
}

fn test_note_detail_wrong_method_reports_allowed_methods() -> bool {
    match resolve_notes_route(notes_test_request("PUT", "/notes/1")) {
        Ok(_) => return false,
        Err(resp) => return resp.status == 405 && str_eq(resp.headers[1].value, "GET, DELETE"),
    }
}

fn test_notes_openapi_is_served_without_database() -> bool
    uses [Net, Crypto.Rng]
{
    let app = App { db: 0, ttl: 0, memory_kib: 0, passes: 0, decoy: "" }
    match answer(app, notes_test_request("GET", "/openapi.json")) {
        Ok(resp) => return resp.status == 200 && json_is_valid(resp.body) && str_contains(resp.body, "\"/notes/{id}\""),
        Err(_) => return false,
    }
}

fn test_note_detail_requires_auth_before_database_lookup() -> bool
    uses [Net, Crypto.Rng]
{
    let app = App { db: 0, ttl: 0, memory_kib: 0, passes: 0, decoy: "" }
    match answer(app, notes_test_request("GET", "/notes/1")) {
        Ok(resp) => return resp.status == 401 && str_eq(resp.headers[1].value, "Bearer"),
        Err(_) => return false,
    }
}
