@[has_globals]
module vsupport

import json2
import time

pub enum ColType {
	col_uuid
	col_str
	col_int
	col_f64
	col_bool
	col_json
	col_time
	col_str_arr
	col_uuid_arr
}

pub struct Column {
pub:
	name string
	typ  ColType
}

@[heap]
pub struct DbSession {
mut:
	tx     &PgTx = unsafe { nil }
	conn   &PgConn = unsafe { nil }
	closed bool
}

pub struct DbConfig {
pub:
	host     string
	port     int
	user     string
	password string
	dbname   string
}

struct PgHolder {
mut:
	config    DbConfig = DbConfig{}
	connected bool
}

__global pg_holder PgHolder

pub fn parse_db_url(url string) !DbConfig {
	mut rest := url
	if rest.starts_with('postgresql://') {
		rest = rest['postgresql://'.len..]
	} else if rest.starts_with('postgres://') {
		rest = rest['postgres://'.len..]
	} else {
		return error('unsupported database url scheme: ${url}')
	}
	at := rest.last_index('@') or { return error('malformed database url: ${url}') }
	userinfo := rest[..at]
	hostpart := rest[at + 1..]
	slash := hostpart.index('/') or { return error('malformed database url: ${url}') }
	hostport := hostpart[..slash]
	dbpart := hostport_db(hostpart[slash + 1..])
	mut user := userinfo
	mut password := ''
	colon := userinfo.index(':') or { -1 }
	if colon >= 0 {
		user = userinfo[..colon]
		password = userinfo[colon + 1..]
	}
	mut host := hostport
	mut port := 5432
	if host.starts_with('[') {
		end := host.index(']') or { return error('malformed host') }
		host = host[1..end]
	} else if hcolon := hostport.last_index(':') {
		host = hostport[..hcolon]
		port = parse_int(hostport[hcolon + 1..]) or { 5432 }
	}
	return DbConfig{
		host: host
		port: port
		user: url_decode(user)
		password: url_decode(password)
		dbname: dbpart
	}
}

fn hostport_db(rest string) string {
	q := rest.index('?') or { return rest }
	return rest[..q]
}

pub fn db_connect(url string) ! {
	if pg_holder.connected {
		return
	}
	config := parse_db_url(url)!
	pg_holder.config = config
	pg_holder.config = config
	// verify connectivity with a probe connection
	mut probe := pg_connect(PgConfig{
		host: config.host
		port: config.port
		user: config.user
		password: config.password
		dbname: config.dbname
	})!
	probe.close()!
	pg_holder.connected = true
}

pub fn db_open() !&DbSession {
	if !pg_holder.connected {
		return error('database is not connected')
	}
	cfg := pg_holder.config
	mut conn := pg_connect(PgConfig{
		host: cfg.host
		port: cfg.port
		user: cfg.user
		password: cfg.password
		dbname: cfg.dbname
	})!
	tx := conn.begin()!
	return &DbSession{tx: tx, conn: conn}
}

pub fn db_connected() bool {
	return pg_holder.connected
}

pub fn db_dispose() ! {
	pg_holder.connected = false
}

pub fn (s &DbSession) ensure_open() ! {
	if s.closed {
		return error('database session is closed')
	}
	if isnil(s.tx) {
		return error('database session has no transaction')
	}
}

pub fn db_exec(mut s DbSession, query string, params []string) ! {
	s.ensure_open()!
	if params.len == 0 {
		s.tx.exec(query)!
	} else {
		s.tx.exec_param_many(query, params)!
	}
}

pub fn db_query(mut s DbSession, query string, params []string) ![]PgRow {
	s.ensure_open()!
	if params.len == 0 {
		return s.tx.exec(query)
	}
	return s.tx.exec_param_many(query, params)
}

pub fn db_query_one(mut s DbSession, query string, params []string) ![]PgRow {
	s.ensure_open()!
	mut rows := []PgRow{}
	if params.len == 0 {
		rows = s.tx.exec(query)!
	} else {
		rows = s.tx.exec_param_many(query, params)!
	}
	return rows
}

pub fn db_query_scalar_int(mut s DbSession, query string, params []string) !int {
	s.ensure_open()!
	mut rows := []PgRow{}
	if params.len == 0 {
		rows = s.tx.exec(query)!
	} else {
		rows = s.tx.exec_param_many(query, params)!
	}
	if rows.len == 0 {
		return 0
	}
	return row_int(rows[0], 0)
}

pub fn db_add(mut s DbSession, table string, cols []Column, vals map[string]string) ! {
	s.ensure_open()!
	mut names := []string{}
	mut params := []string{}
	for col in cols {
		if v := vals[col.name] {
			names << col.name
			params << v
		}
	}
	if names.len == 0 {
		return
	}
	mut placeholders := []string{}
	for i in 0 .. params.len {
		placeholders << '$${i + 1}'
	}
	stmt := 'INSERT INTO ${table} (${names.join(', ')}) VALUES (${placeholders.join(', ')})'
	s.tx.exec_param_many(stmt, params)!
}

pub fn db_update(mut s DbSession, table string, cols []Column, vals map[string]string, where_col string, where_val string) ! {
	s.ensure_open()!
	mut sets := []string{}
	mut params := []string{}
	mut i := 0
	for col in cols {
		if v := vals[col.name] {
			if col.name == where_col {
				continue
			}
			i++
			sets << '${col.name} = $${i}'
			params << v
		}
	}
	if sets.len == 0 {
		return
	}
	i++
	stmt := 'UPDATE ${table} SET ${sets.join(', ')} WHERE ${where_col} = $${i}'
	params << where_val
	s.tx.exec_param_many(stmt, params)!
}

pub fn db_delete(mut s DbSession, table string, where_col string, where_val string) ! {
	s.ensure_open()!
	stmt := 'DELETE FROM ${table} WHERE ${where_col} = $1'
	s.tx.exec_param_many(stmt, [where_val])!
}

pub fn db_flush(mut s DbSession) ! {
	s.ensure_open()!
}

pub fn db_commit(mut s DbSession) ! {
	if s.closed {
		return
	}
	if !isnil(s.tx) {
		s.tx.commit() or {}
		// start a fresh transaction on the same connection so the session
		// remains usable after an explicit commit (SQLAlchemy semantics)
		if !isnil(s.conn) {
			s.tx = s.conn.begin() or { unsafe { nil } }
		}
	}
}

pub fn db_rollback(mut s DbSession) ! {
	if s.closed {
		return
	}
	if !isnil(s.tx) {
		s.tx.rollback() or {}
	}
	if !isnil(s.conn) {
		s.conn.close() or {}
	}
	s.closed = true
}

pub fn db_close(mut s DbSession) ! {
	if s.closed {
		return
	}
	if !isnil(s.tx) {
		s.tx.rollback() or {}
	}
	if !isnil(s.conn) {
		s.conn.close() or {}
	}
	s.closed = true
}

// ---------------------------------------------------------------------------
// Row value extraction helpers (column order = SELECT column order)
// ---------------------------------------------------------------------------

pub fn row_str(r PgRow, i int) string {
	return r.val_opt(i) or { '' }
}

pub fn row_opt_str(r PgRow, i int) ?string {
	return r.val_opt(i)
}

pub fn row_int(r PgRow, i int) int {
	v := r.val_opt(i) or { return 0 }
	return parse_int(v) or { 0 }
}

pub fn row_opt_int(r PgRow, i int) ?int {
	v := r.val_opt(i) or { return none }
	return parse_int(v) or { none }
}

pub fn row_f64(r PgRow, i int) f64 {
	v := r.val_opt(i) or { return 0.0 }
	return parse_float(v) or { 0.0 }
}

pub fn row_opt_f64(r PgRow, i int) ?f64 {
	v := r.val_opt(i) or { return none }
	return parse_float(v) or { none }
}

pub fn row_bool(r PgRow, i int) bool {
	v := r.val_opt(i) or { return false }
	return v == 't' || v == 'true' || v == '1'
}

pub fn row_opt_bool(r PgRow, i int) ?bool {
	v := r.val_opt(i) or { return none }
	return v == 't' || v == 'true' || v == '1'
}

pub fn row_uuid(r PgRow, i int) Uuid {
	v := r.val_opt(i) or { return Uuid{} }
	return uuid_parse(v) or { Uuid{} }
}

pub fn row_opt_uuid(r PgRow, i int) ?Uuid {
	v := r.val_opt(i) or { return none }
	return uuid_parse(v) or { none }
}

pub fn row_time(r PgRow, i int) time.Time {
	v := r.val_opt(i) or { return time.unix(0).local_to_utc() }
	return parse_pg_time(v)
}

pub fn row_opt_time(r PgRow, i int) ?time.Time {
	v := r.val_opt(i) or { return none }
	return parse_pg_time(v)
}

pub fn row_json(r PgRow, i int) json2.Any {
	v := r.val_opt(i) or { return json2.Any(json2.Null{}) }
	decoded := json2.decode[json2.Any](v) or { return json2.Any(json2.Null{}) }
	return decoded
}

pub fn row_json_obj(r PgRow, i int) map[string]json2.Any {
	v := row_json(r, i)
	match v {
		map[string]json2.Any { return v }
		else { return map[string]json2.Any{} }
	}
}

pub fn row_json_arr(r PgRow, i int) []json2.Any {
	v := row_json(r, i)
	match v {
		[]json2.Any { return v }
		else { return []json2.Any{} }
	}
}

fn parse_pg_array(s string) []string {
	mut out := []string{}
	mut txt := s.trim_space()
	if txt.len < 2 || !txt.starts_with('{') {
		return out
	}
	txt = txt[1..txt.len - 1]
	mut cur := ''
	mut in_quotes := false
	mut i := 0
	for i < txt.len {
		c := txt[i]
		if in_quotes {
			if c == `\\` && i + 1 < txt.len {
				cur += txt[i + 1..i + 2]
				i += 2
				continue
			}
			if c == `"` {
				in_quotes = false
				i++
				continue
			}
			cur += c.ascii_str()
			i++
			continue
		}
		match c {
			`"` {
				in_quotes = true
				i++
			}
			`,` {
				out << cur
				cur = ''
				i++
			}
			else {
				cur += c.ascii_str()
				i++
			}
		}
	}
	if cur != '' || txt.ends_with(',') {
		out << cur
	}
	return out
}

pub fn row_str_arr(r PgRow, i int) []string {
	v := r.val_opt(i) or { return []string{} }
	return parse_pg_array(v)
}

pub fn row_opt_str_arr(r PgRow, i int) ?[]string {
	v := r.val_opt(i) or { return none }
	return parse_pg_array(v)
}

pub fn row_uuid_arr(r PgRow, i int) []Uuid {
	vals := row_str_arr(r, i)
	mut out := []Uuid{}
	for v in vals {
		u := uuid_parse(v) or { continue }
		out << u
	}
	return out
}

// ---------------------------------------------------------------------------
// Value formatting for INSERT/UPDATE
// ---------------------------------------------------------------------------

fn pg_quote_array_element(s string) string {
	return '"' + s.replace('\\', '\\\\').replace('"', '\\"') + '"'
}

pub fn str_arr_literal(arr []string) string {
	mut parts := []string{}
	for v in arr {
		parts << pg_quote_array_element(v)
	}
	return '{' + parts.join(',') + '}'
}

pub fn uuid_arr_literal(arr []Uuid) string {
	mut parts := []string{}
	for v in arr {
		parts << pg_quote_array_element(v.str())
	}
	return '{' + parts.join(',') + '}'
}

pub fn bool_sql(b bool) string {
	return if b { 'true' } else { 'false' }
}

pub fn time_sql(t time.Time) string {
	return isoformat(t)
}

pub fn uuid_sql(u Uuid) string {
	return u.str()
}

pub fn row_json_arr_str(r PgRow, i int) []string {
	arr := row_json_arr(r, i)
	mut out := []string{}
	for v in arr {
		match v {
			string { out << v }
			else {}
		}
	}
	return out
}
