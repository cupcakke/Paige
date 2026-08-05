module vsupport

import net
import crypto.md5
import crypto.hmac
import crypto.sha256
import encoding.base64
import time

// Pure-V PostgreSQL wire-protocol v3 client (no external C library).
// Supports trust, cleartext, MD5 and SCRAM-SHA-256 authentication, simple
// queries and parameterised statements, and explicit transactions.

pub struct PgConfig {
pub:
	host     string = 'localhost'
	port     int    = 5432
	user     string
	password string
	dbname   string
}

pub struct PgRow {
pub:
	vals []?string
}

pub fn (r PgRow) val_opt(i int) ?string {
	if i < 0 || i >= r.vals.len {
		return none
	}
	return r.vals[i]
}

pub fn (r PgRow) values() []string {
	mut out := []string{}
	for v in r.vals {
		out << (v or { '' })
	}
	return out
}

pub struct PgResult {
pub:
	cols  map[string]int
	names []string
	rows  []PgRow
}

pub struct PgConn {
mut:
	conn           &net.TcpConn = unsafe { nil }
	config         PgConfig
	closed         bool
	server_version string
}

pub fn pg_connect(config PgConfig) !&PgConn {
	mut conn := net.dial_tcp('${config.host}:${config.port}')!
	mut c := &PgConn{
		conn: conn
		config: config
	}
	c.startup()!
	return c
}

fn (mut c PgConn) write_bytes(data []u8) ! {
	c.conn.write(data)!
}

fn (mut c PgConn) read_exact(n int) ![]u8 {
	mut out := []u8{}
	mut remaining := n
	for remaining > 0 {
		mut buf := []u8{len: remaining}
		got := c.conn.read(mut buf) or { return error('postgres connection lost') }
		if got == 0 {
			return error('postgres connection closed')
		}
		out << buf[..got]
		remaining -= got
	}
	return out
}

fn (mut c PgConn) read_u8() !u8 {
	b := c.read_exact(1)!
	return b[0]
}

fn (mut c PgConn) read_i16() !i16 {
	b := c.read_exact(2)!
	return i16(u16(b[0]) << 8 | u16(b[1]))
}

fn (mut c PgConn) read_i32() !i32 {
	b := c.read_exact(4)!
	return i32(u32(b[0]) << 24 | u32(b[1]) << 16 | u32(b[2]) << 8 | u32(b[3]))
}

fn (mut c PgConn) read_cstring() !string {
	mut out := []u8{}
	for {
		b := c.read_exact(1)!
		if b[0] == 0 {
			return out.bytestr()
		}
		out << b[0]
	}
	return error('unterminated cstring')
}

fn (mut c PgConn) read_message() !(u8, []u8) {
	typ := c.read_u8()!
	length := c.read_i32()!
	if length < 4 {
		return error('invalid postgres message length')
	}
	payload := c.read_exact(int(length) - 4)!
	return typ, payload
}

fn (mut c PgConn) send_message(typ u8, payload []u8) ! {
	mut msg := []u8{len: 1 + 4 + payload.len}
	msg[0] = typ
	length := 4 + payload.len
	msg[1] = u8((length >> 24) & 0xff)
	msg[2] = u8((length >> 16) & 0xff)
	msg[3] = u8((length >> 8) & 0xff)
	msg[4] = u8(length & 0xff)
	for i, b in payload {
		msg[5 + i] = b
	}
	c.write_bytes(msg)!
}

fn (mut c PgConn) send_query(query string) ! {
	c.send_message(`Q`, bytes_cat(query.bytes(), [u8(0)]))!
}

fn (mut c PgConn) startup() ! {
	mut payload := []u8{}
	payload << u8(0)
	payload << u8(0)
	payload << u8(0)
	payload << u8(3) // protocol 3.0
	for key in ['user', 'database', 'client_encoding'] {
		val := match key {
			'user' { c.config.user }
			'database' { c.config.dbname }
			else { 'UTF8' }
		}
		payload << key.bytes()
		payload << u8(0)
		payload << val.bytes()
		payload << u8(0)
	}
	payload << u8(0)
	mut msg := []u8{len: 4 + payload.len}
	length := 4 + payload.len
	msg[0] = u8((length >> 24) & 0xff)
	msg[1] = u8((length >> 16) & 0xff)
	msg[2] = u8((length >> 8) & 0xff)
	msg[3] = u8(length & 0xff)
	for i, b in payload {
		msg[4 + i] = b
	}
	c.write_bytes(msg)!

	// authentication loop
	for {
		typ, body := c.read_message()!
		match typ {
			`R` {
				auth_type := i32(u32(body[0]) << 24 | u32(body[1]) << 16 | u32(body[2]) << 8 | u32(body[3]))
				match auth_type {
					0 {
						// trust auth - done
					}
					3 {
						// cleartext password
						c.send_message(`p`, bytes_cat(c.config.password.bytes(), [u8(0)]))!
					}
					5 {
						// md5
						salt := body[4..8]
						inner := md5.hexhash(c.config.password + c.config.user)
						outer_input := bytes_cat(inner.bytes(), salt)
						digest := md5.sum(outer_input)
						mut hex := 'md5'
						for b in digest {
							hex += '${b:02x}'
						}
						c.send_message(`p`, bytes_cat(hex.bytes(), [u8(0)]))!
					}
					10 {
						// SASL - choose SCRAM-SHA-256
						mechs := parse_sasl_mechanisms(body[4..])
						if 'SCRAM-SHA-256' !in mechs {
							return error('postgres: no supported SASL mechanism offered')
						}
						c.scram_auth()!
					}
					else {
						return error('postgres: unsupported authentication method ${auth_type}')
					}
				}
			}
			`S` {
				name := read_cstring_from(body, 0)!
				rest := body[name.len + 1..]
				value := read_cstring_from(rest, 0) or { '' }
				if name == 'server_version' {
					c.server_version = value
				}
			}
			`K` {}
			`E` {
				return error(pg_error_message(body))
			}
			`Z` {
				return
			}
			`N` {}
			else {}
		}
	}
}

fn read_cstring_from(data []u8, start int) !string {
	mut out := []u8{}
	mut i := start
	for i < data.len {
		if data[i] == 0 {
			return out.bytestr()
		}
		out << data[i]
		i++
	}
	return error('unterminated cstring')
}

fn parse_sasl_mechanisms(data []u8) []string {
	mut mechs := []string{}
	mut i := 0
	for i < data.len {
		mut name := []u8{}
		for i < data.len && data[i] != 0 {
			name << data[i]
			i++
		}
		if name.len > 0 {
			mechs << name.bytestr()
		}
		i++
	}
	return mechs
}

fn (mut c PgConn) scram_auth() ! {
	client_nonce := uuid_hex(18)
	client_first_bare := 'n=,r=${client_nonce}'
	client_first := 'n,,${client_first_bare}'
	c.send_message(`p`, client_first.bytes())!

	// expect AuthenticationSASLContinue (R, type 11)
	typ, body := c.read_message()!
	if typ != `R` {
		return error('postgres: expected SASL continue')
	}
	auth_type := i32(u32(body[0]) << 24 | u32(body[1]) << 16 | u32(body[2]) << 8 | u32(body[3]))
	if auth_type != 11 {
		return error('postgres: unexpected auth message')
	}
	server_first := body[4..].bytestr()
	nonce, salt_b64, iterations := parse_scram_server_first(server_first)!
	salt := base64_decode(salt_b64) or { return error('postgres: bad scram salt') }

	salted_password := pbkdf2_hmac_sha256(c.config.password.bytes(), salt, iterations, 32)
	client_key := hmac.new(salted_password, 'Client Key'.bytes(), sha256.sum, 64)
	stored_key := sha256.sum(client_key)
	auth_message := '${client_first_bare},${server_first},c=biws,r=${nonce}'
	client_signature := hmac.new(stored_key, auth_message.bytes(), sha256.sum, 64)
	mut client_proof := []u8{len: client_key.len}
	for i in 0 .. client_key.len {
		client_proof[i] = client_key[i] ^ client_signature[i]
	}
	client_final := 'c=biws,r=${nonce},p=${base64.encode(client_proof)}'
	c.send_message(`p`, client_final.bytes())!

	// expect AuthenticationSASLFinal (R, type 12)
	typ2, body2 := c.read_message()!
	if typ2 != `R` {
		return error('postgres: expected SASL final')
	}
	auth_type2 := i32(u32(body2[0]) << 24 | u32(body2[1]) << 16 | u32(body2[2]) << 8 | u32(body2[3]))
	if auth_type2 != 12 {
		return error('postgres: unexpected auth message')
	}
	server_final := body2[4..].bytestr()
	server_signature_b64 := parse_scram_server_final(server_final) or { return error('postgres: scram verification failed') }
	server_key := hmac.new(salted_password, 'Server Key'.bytes(), sha256.sum, 64)
	expected := hmac.new(server_key, auth_message.bytes(), sha256.sum, 64)
	actual := base64_decode(server_signature_b64) or { return error('postgres: bad server signature') }
	if expected.len != actual.len {
		return error('postgres: scram server signature mismatch')
	}
	for i in 0 .. expected.len {
		if expected[i] != actual[i] {
			return error('postgres: scram server signature mismatch')
		}
	}
}

fn pbkdf2_hmac_sha256(password []u8, salt []u8, iterations int, key_length int) []u8 {
	mut out := []u8{}
	mut block := 1
	for out.len < key_length {
		mut u := hmac.new(password, bytes_cat(salt, [u8(block >> 24), u8((block >> 16) & 0xff), u8((block >> 8) & 0xff), u8(block & 0xff)]), sha256.sum, 64)
		mut t := u.clone()
		for _ in 1 .. iterations {
			u = hmac.new(password, u, sha256.sum, 64)
			for i in 0 .. t.len {
				t[i] = t[i] ^ u[i]
			}
		}
		out << t
		block++
	}
	return out[..key_length]
}

fn parse_scram_server_first(s string) !(string, string, int) {
	mut nonce := ''
	mut salt := ''
	mut iterations := 0
	for part in s.split(',') {
		if part.starts_with('r=') {
			nonce = part[2..]
		} else if part.starts_with('s=') {
			salt = part[2..]
		} else if part.starts_with('i=') {
			iterations = parse_int(part[2..]) or { 0 }
		}
	}
	if nonce == '' || salt == '' || iterations <= 0 {
		return error('postgres: malformed scram server-first message')
	}
	return nonce, salt, iterations
}

fn parse_scram_server_final(s string) !string {
	if s.starts_with('e=') {
		return error('postgres: scram error: ${s[2..]}')
	}
	if s.starts_with('v=') {
		return s[2..]
	}
	return error('postgres: malformed scram server-final message')
}

fn pg_error_message(body []u8) string {
	mut severity := 'ERROR'
	mut code := ''
	mut message := 'postgres error'
	mut i := 0
	for i < body.len {
		field := body[i]
		i++
		val := read_cstring_from(body, i) or { break }
		i += val.len + 1
		match field {
			`S` { severity = val }
			`C` { code = val }
			`M` { message = val }
			else {}
		}
	}
	if code != '' {
		return '${severity}: ${code}: ${message}'
	}
	return '${severity}: ${message}'
}

fn (c &PgConn) parse_row_description(body []u8) ([]string, map[string]int) {
	mut names := []string{}
	mut cols := map[string]int{}
	if body.len < 2 {
		return names, cols
	}
	field_count := int(u16(body[0]) << 8 | u16(body[1]))
	mut i := 2
	for _ in 0 .. field_count {
		name := read_cstring_from(body, i) or { break }
		names << name
		cols[name] = names.len - 1
		i += name.len + 1 + 18
	}
	return names, cols
}

fn (c &PgConn) parse_data_row(body []u8, field_count int) PgRow {
	mut vals := []?string{}
	if body.len < 2 {
		return PgRow{vals: vals}
	}
	count := int(u16(body[0]) << 8 | u16(body[1]))
	mut i := 2
	for _ in 0 .. count {
		if i + 4 > body.len {
			break
		}
		length := int(u32(body[i]) << 24 | u32(body[i + 1]) << 16 | u32(body[i + 2]) << 8 | u32(body[i + 3]))
		i += 4
		if length < 0 {
			vals << none
		} else {
			vals << body[i..i + length].bytestr()
			i += length
		}
	}
	return PgRow{vals: vals}
}

pub fn (mut c PgConn) close() ! {
	if c.closed {
		return
	}
	c.send_message(`X`, []) or {}
	c.closed = true
	c.conn.close() or {}
}

pub fn (mut c PgConn) exec(query string) ![]PgRow {
	return c.exec_param_many(query, []string{})
}

pub fn (mut c PgConn) exec_result(query string) !PgResult {
	c.send_query(query)!
	mut names := []string{}
	mut cols := map[string]int{}
	mut rows := []PgRow{}
	mut field_count := 0
	for {
		typ, body := c.read_message()!
		match typ {
			`T` {
				names, cols = c.parse_row_description(body)
				field_count = names.len
			}
			`D` {
				rows << c.parse_data_row(body, field_count)
			}
			`C`, `I`, `E`, `n` {}
			`Z` {
				break
			}
			`N` {}
			else {}
		}
	}
	return PgResult{
		cols: cols
		names: names
		rows: rows
	}
}

pub fn (mut c PgConn) exec_one(query string) !PgRow {
	rows := c.exec(query)!
	if rows.len == 0 {
		return error('no rows returned')
	}
	return rows[0]
}

pub fn (mut c PgConn) q_string(query string) !string {
	rows := c.exec(query)!
	if rows.len == 0 {
		return error('no rows returned')
	}
	return rows[0].val_opt(0) or { '' }
}

pub fn (mut c PgConn) exec_param_many(query string, params []string) ![]PgRow {
	// Parse (unnamed statement)
	mut parse_payload := []u8{}
	parse_payload << u8(0) // unnamed statement
	parse_payload << query.bytes()
	parse_payload << u8(0)
	parse_payload << u8(0)
	parse_payload << u8(0) // no parameter types
	c.send_message(`P`, parse_payload)!

	// Bind
	mut bind := []u8{}
	bind << `B`
	bind << u8(0) // unnamed portal
	bind << u8(0) // unnamed statement
	bind << u8(0) // no param format codes (all text)
	bind << u8(params.len >> 8)
	bind << u8(params.len & 0xff)
	for p in params {
		bind << u8((p.len >> 24) & 0xff)
		bind << u8((p.len >> 16) & 0xff)
		bind << u8((p.len >> 8) & 0xff)
		bind << u8(p.len & 0xff)
		bind << p.bytes()
	}
	bind << u8(0) // no result format codes (all text)
	c.send_message(`B`, bind[1..])!

	// Execute
	c.send_message(`E`, [u8(0), u8(0), u8(0), u8(0), u8(0)])!

	// Sync
	c.send_message(`S`, [])!

	mut rows := []PgRow{}
	mut field_count := 0
	for {
		typ, body := c.read_message()!
		match typ {
			`1`, `2`, `n` {}
			`T` {
				names, _ := c.parse_row_description(body)
				field_count = names.len
			}
			`D` {
				rows << c.parse_data_row(body, field_count)
			}
			`C`, `I` {}
			`E` {
				return error(pg_error_message(body))
			}
			`Z` {
				break
			}
			`N` {}
			else {}
		}
	}
	return rows
}

// ---------------------------------------------------------------------------
// Transactions
// ---------------------------------------------------------------------------

pub struct PgTx {
mut:
	conn &PgConn = unsafe { nil }
	done bool
}

pub fn (mut c PgConn) begin() !&PgTx {
	c.send_query('BEGIN')!
	mut ready := false
	for !ready {
		typ, body := c.read_message()!
		match typ {
			`E` { return error(pg_error_message(body)) }
			`Z` { ready = true }
			`C`, `N` {}
			else {}
		}
	}
	return &PgTx{conn: c}
}

fn (mut t PgTx) ensure_active() ! {
	if t.done {
		return error('transaction is already finished')
	}
	if isnil(t.conn) {
		return error('transaction has no connection')
	}
}

fn (mut t PgTx) finish() {
	if t.done {
		return
	}
	t.done = true
}

pub fn (mut t PgTx) exec(query string) ![]PgRow {
	t.ensure_active()!
	return t.conn.exec(query)
}

pub fn (mut t PgTx) exec_result(query string) !PgResult {
	t.ensure_active()!
	return t.conn.exec_result(query)
}

pub fn (mut t PgTx) exec_one(query string) !PgRow {
	t.ensure_active()!
	return t.conn.exec_one(query)
}

pub fn (mut t PgTx) exec_param_many(query string, params []string) ![]PgRow {
	t.ensure_active()!
	return t.conn.exec_param_many(query, params)
}

pub fn (mut t PgTx) q_string(query string) !string {
	t.ensure_active()!
	return t.conn.q_string(query)
}

pub fn (mut t PgTx) commit() ! {
	t.ensure_active()!
	defer {
		t.finish()
	}
	t.conn.send_query('COMMIT')!
	mut ready := false
	for !ready {
		typ, body := t.conn.read_message()!
		match typ {
			`E` { return error(pg_error_message(body)) }
			`Z` { ready = true }
			`C`, `N` {}
			else {}
		}
	}
}

pub fn (mut t PgTx) rollback() ! {
	t.ensure_active()!
	defer {
		t.finish()
	}
	t.conn.send_query('ROLLBACK')!
	mut ready := false
	for !ready {
		typ, body := t.conn.read_message()!
		match typ {
			`E` { return error(pg_error_message(body)) }
			`Z` { ready = true }
			`C`, `N` {}
			else {}
		}
	}
}

pub fn (mut t PgTx) raw() !&PgConn {
	t.ensure_active()!
	return t.conn
}

pub fn pg_now() time.Time {
	return now_utc()
}
