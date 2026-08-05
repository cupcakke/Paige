module vsupport

import net
import net.http
import json2
import compress.gzip as cgzip
import crypto.sha1
import encoding.base64
import os
import time

pub struct HttpUploadFile {
pub:
	filename    string
	content_type string
	data        []u8
}

pub struct HttpRequest {
pub:
	method      string
	path        string
	raw_target  string
	http_version string
	body        []u8
	client_host string
pub mut:
	headers     map[string]string
	query       map[string]string
	params      map[string]string
	form        map[string]string
	files       []HttpUploadFile
}

pub fn (req &HttpRequest) header(name string) string {
	key := name.to_lower()
	return req.headers[key] or { '' }
}

pub fn (req &HttpRequest) query_param(name string, def string) string {
	return req.query[name] or { def }
}

pub fn (req &HttpRequest) path_param(name string) string {
	return req.params[name] or { '' }
}

pub struct HttpResponse {
pub mut:
	status  int
	headers map[string]string
	body    []u8
}

pub fn json_response(v map[string]json2.Any, status int) HttpResponse {
	mut h := map[string]string{}
	h['Content-Type'] = 'application/json'
	return HttpResponse{
		status: status
		headers: h
		body: encode(v).bytes()
	}
}

pub fn json_response_arr(v []json2.Any, status int) HttpResponse {
	mut h := map[string]string{}
	h['Content-Type'] = 'application/json'
	return HttpResponse{
		status: status
		headers: h
		body: encode_arr(v).bytes()
	}
}

pub fn text_response(s string, status int, content_type string) HttpResponse {
	mut h := map[string]string{}
	h['Content-Type'] = content_type
	return HttpResponse{
		status: status
		headers: h
		body: s.bytes()
	}
}

pub fn html_response(s string, status int) HttpResponse {
	return text_response(s, status, 'text/html; charset=utf-8')
}

pub fn file_response(path string, media_type string, extra_headers map[string]string) HttpResponse {
	mut h := map[string]string{}
	if media_type != '' {
		h['Content-Type'] = media_type
	}
	for k, v in extra_headers {
		h[k] = v
	}
	if !os.exists(path) {
		return HttpResponse{
			status: 404
			headers: h
			body: 'File not found'.bytes()
		}
	}
	data := os.read_bytes(path) or { return HttpResponse{ status: 500, headers: h } }
	h['Content-Length'] = '${data.len}'
	return HttpResponse{
		status: 200
		headers: h
		body: data
	}
}

pub fn redirect_response(url string, status int) HttpResponse {
	mut h := map[string]string{}
	h['Location'] = url
	return HttpResponse{
		status: status
		headers: h
	}
}

pub struct HttpError {
pub:
	status  int
	detail  string
	headers map[string]string
}

pub fn (e HttpError) msg() string {
	return e.detail
}

pub fn (e HttpError) code() int {
	return 0
}

pub fn http_error(status int, detail string) HttpError {
	return HttpError{status: status, detail: detail}
}

pub type Handler = fn (req HttpRequest, ctx &Ctx) !HttpResponse

pub struct Route {
pub:
	method  string
	pattern string
	handler Handler
}

pub struct WsRoute {
pub:
	pattern string
	handler fn (mut conn WsConn, params map[string]string)
}

pub struct Ctx {
pub mut:
	request_id     string
	correlation_id string
	background     &Background
	db             &DbSession = unsafe { nil }
}

pub fn (ctx &Ctx) session() &DbSession {
	return ctx.db
}

pub struct CorsConfig {
pub:
	enabled           bool
	origins           []string
	allow_credentials bool
	expose_headers    []string
}

pub struct AccessLogEntry {
pub:
	method     string
	path       string
	status     int
	elapsed_ms f64
}

pub struct App {
pub mut:
	routes             []Route
	ws_routes          []WsRoute
	cors               CorsConfig
	gzip_min_size      int
	request_ids        bool
	db_enabled         bool
	db_factory         fn () !&DbSession = db_open
	background         &Background
	error_handler      fn (err IError, req HttpRequest) HttpResponse = default_error_handler
	access_log_handler fn (entry AccessLogEntry)
	startup_hooks      []fn ()
	shutdown_hooks     []fn ()
	server             net.TcpListener
	started            bool
}

pub fn new_app() &App {
	return &App{
		background: new_background(4)
		request_ids: true
	}
}

fn default_error_handler(err IError, req HttpRequest) HttpResponse {
	if err is HttpError {
		mut body := map[string]json2.Any{}
		body['detail'] = json2.Any(err.detail)
		return json_response(body, err.status)
	}
	mut body := map[string]json2.Any{}
	body['success'] = json2.Any(false)
	mut errors := []json2.Any{}
	mut e := map[string]json2.Any{}
	e['code'] = json2.Any('INTERNAL_ERROR')
	e['message'] = json2.Any(err.msg())
	errors << json2.Any(e)
	body['errors'] = json2.Any(errors)
	return json_response(body, 500)
}

pub fn (mut app App) get(pattern string, handler Handler) {
	app.routes << Route{method: 'GET', pattern: pattern, handler: handler}
}

pub fn (mut app App) post(pattern string, handler Handler) {
	app.routes << Route{method: 'POST', pattern: pattern, handler: handler}
}

pub fn (mut app App) put(pattern string, handler Handler) {
	app.routes << Route{method: 'PUT', pattern: pattern, handler: handler}
}

pub fn (mut app App) delete(pattern string, handler Handler) {
	app.routes << Route{method: 'DELETE', pattern: pattern, handler: handler}
}

pub fn (mut app App) ws(pattern string, handler fn (mut conn WsConn, params map[string]string)) {
	app.ws_routes << WsRoute{pattern: pattern, handler: handler}
}

pub fn (mut app App) include_router(prefix string, router Router) {
	for r in router.routes {
		app.routes << Route{
			method: r.method
			pattern: join_pattern(prefix, r.pattern)
			handler: r.handler
		}
	}
	for r in router.ws_routes {
		app.ws_routes << WsRoute{
			pattern: join_pattern(prefix, r.pattern)
			handler: r.handler
		}
	}
}

fn join_pattern(prefix string, pattern string) string {
	if prefix == '' {
		return pattern
	}
	if prefix.ends_with('/') && pattern.starts_with('/') {
		return prefix + pattern[1..]
	}
	if prefix.ends_with('/') || pattern.starts_with('/') {
		return prefix + pattern
	}
	return prefix + '/' + pattern
}

pub struct Router {
pub mut:
	routes    []Route
	ws_routes []WsRoute
}

pub fn new_router() Router {
	return Router{}
}

pub fn (mut r Router) get(pattern string, handler Handler) {
	r.routes << Route{method: 'GET', pattern: pattern, handler: handler}
}

pub fn (mut r Router) post(pattern string, handler Handler) {
	r.routes << Route{method: 'POST', pattern: pattern, handler: handler}
}

pub fn (mut r Router) put(pattern string, handler Handler) {
	r.routes << Route{method: 'PUT', pattern: pattern, handler: handler}
}

pub fn (mut r Router) delete(pattern string, handler Handler) {
	r.routes << Route{method: 'DELETE', pattern: pattern, handler: handler}
}

pub fn (mut r Router) ws(pattern string, handler fn (mut conn WsConn, params map[string]string)) {
	r.ws_routes << WsRoute{pattern: pattern, handler: handler}
}

fn split_path(path string) []string {
	mut parts := []string{}
	for seg in path.split('/') {
		if seg != '' {
			parts << seg
		}
	}
	return parts
}

fn match_pattern(pattern string, path string) ?map[string]string {
	pattern_parts := split_path(pattern)
	path_parts := split_path(path)
	if pattern_parts.len != path_parts.len {
		return none
	}
	mut params := map[string]string{}
	for i in 0 .. pattern_parts.len {
		p := pattern_parts[i]
		if p.starts_with('{') && p.ends_with('}') {
			name := p[1..p.len - 1]
			params[name] = url_decode(path_parts[i])
		} else if p != path_parts[i] {
			return none
		}
	}
	return params
}

pub fn (app &App) handle(req HttpRequest, mut ctx Ctx) !HttpResponse {
	mut path := req.path
	if path.len > 1 && path.ends_with('/') {
		path = path[..path.len - 1]
	}
	for route in app.routes {
		if route.method != req.method {
			continue
		}
		if params := match_pattern(route.pattern, path) {
			mut request := req
			for k, v in params {
				request.params[k] = v
			}
			return route.handler(request, &ctx)
		}
	}
	return http_error(404, 'Not Found')
}

// ---------------------------------------------------------------------------
// HTTP/1.1 server
// ---------------------------------------------------------------------------

pub fn (mut app App) listen_and_serve(host string, port int) ! {
	for hook in app.startup_hooks {
		hook()
	}
	app.started = true
	mut listener := net.listen_tcp(.ip, '${host}:${port}', net.ListenOptions{})!
	app.server = listener
	eprintln('AgentOS listening on ${host}:${port}')
	for {
		mut conn := listener.accept() or { continue }
		spawn app.handle_conn(mut conn)
	}
}

fn (mut app App) handle_conn(mut conn &net.TcpConn) {
	for {
		req := read_request(mut conn) or { return }
		if req.method == '' {
			break
		}
		if req.method == 'GET' && req.header('upgrade').to_lower() == 'websocket' {
			if app.try_websocket(mut conn, req) {
				return
			}
		}
		mut resp := app.process_request(req, mut conn) or {
			mut err_resp := app.error_handler(err, req)
			finish_response(mut conn, req, mut err_resp, app) or { return }
			break
		}
		keep_alive := should_keep_alive(req)
		finish_response(mut conn, req, mut resp, app) or { break }
		if !keep_alive {
			break
		}
		if resp.status >= 400 {
			break
		}
	}
	conn.close() or {}
}

fn (mut app App) try_websocket(mut conn &net.TcpConn, req HttpRequest) bool {
	for route in app.ws_routes {
		if params := match_pattern(route.pattern, req.path) {
			mut ws_conn := accept_websocket(mut conn, req) or { return false }
			spawn route.handler(mut ws_conn, params)
			return true
		}
	}
	return false
}

fn should_keep_alive(req HttpRequest) bool {
	conn_header := req.header('connection').to_lower()
	if req.http_version == 'HTTP/1.0' {
		return conn_header == 'keep-alive'
	}
	return conn_header != 'close'
}

fn (mut app App) process_request(req HttpRequest, mut conn &net.TcpConn) !HttpResponse {
	if req.method == 'OPTIONS' && app.cors.enabled {
		mut resp := HttpResponse{status: 204}
		apply_cors(mut app, mut resp)
		return resp
	}

	mut ctx := Ctx{
		background: app.background
	}
	mut req_mut := req
	if app.request_ids {
		request_id := if req.header('x-request-id') != '' { req.header('x-request-id') } else { uuid_hex(16) }
		correlation_id := if req.header('x-correlation-id') != '' { req.header('x-correlation-id') } else { request_id }
		ctx.request_id = request_id
		ctx.correlation_id = correlation_id
		set_correlation_id(correlation_id)
		req_mut.headers['x-request-id'] = request_id
		req_mut.headers['x-correlation-id'] = correlation_id
	}

	if app.db_enabled {
		ctx.db = app.db_factory() or {
			inner_err := error('database session could not be opened: ${err.msg()}')
			mut err_resp := app.error_handler(inner_err, req_mut)
			return apply_response_headers(mut app, mut req_mut, mut err_resp)
		}
	}

	start := monotonic_ms()
	mut resp := app.handle(req_mut, mut ctx) or {
		if !isnil(ctx.db) {
			db_rollback(mut ctx.db) or {}
			db_close(mut ctx.db) or {}
		}
		mut err_resp := app.error_handler(err, req_mut)
		elapsed := f64(monotonic_ms() - start) / 1000.0
		log_access(app, req_mut, err_resp.status, elapsed)
		return apply_response_headers(mut app, mut req_mut, mut err_resp)
	}
	if !isnil(ctx.db) && !ctx.db.closed {
		db_commit(mut ctx.db) or {
			db_rollback(mut ctx.db) or {}
		}
		db_close(mut ctx.db) or {}
	}
	elapsed := f64(monotonic_ms() - start) / 1000.0
	log_access(app, req_mut, resp.status, elapsed)
	return apply_response_headers(mut app, mut req_mut, mut resp)
}

fn log_access(app &App, req HttpRequest, status int, elapsed f64) {
	if !isnil(app.access_log_handler) {
		app.access_log_handler(AccessLogEntry{
			method: req.method
			path: req.path
			status: status
			elapsed_ms: elapsed
		})
	}
}

fn apply_response_headers(mut app App, mut req HttpRequest, mut resp HttpResponse) HttpResponse {
	if app.request_ids {
		resp.headers['X-Request-ID'] = req.header('x-request-id')
		resp.headers['X-Correlation-ID'] = req.header('x-correlation-id')
	}
	apply_cors(mut app, mut resp)
	if app.gzip_min_size > 0 && resp.body.len >= app.gzip_min_size && resp.status >= 200
		&& req.header('accept-encoding').contains('gzip') {
		compressed := cgzip.compress(resp.body) or { resp.body }
		if compressed.len < resp.body.len {
			resp.body = compressed
			resp.headers['Content-Encoding'] = 'gzip'
		}
	}
	return resp
}

fn apply_cors(mut app App, mut resp HttpResponse) {
	if !app.cors.enabled {
		return
	}
	origins := app.cors.origins
	if origins.len > 0 {
		resp.headers['Access-Control-Allow-Origin'] = origins.join(',')
	} else {
		resp.headers['Access-Control-Allow-Origin'] = '*'
	}
	if app.cors.allow_credentials {
		resp.headers['Access-Control-Allow-Credentials'] = 'true'
	}
	resp.headers['Access-Control-Allow-Methods'] = 'GET, POST, PUT, DELETE, OPTIONS'
	resp.headers['Access-Control-Allow-Headers'] = '*'
	if app.cors.expose_headers.len > 0 {
		resp.headers['Access-Control-Expose-Headers'] = app.cors.expose_headers.join(', ')
	}
}

fn finish_response(mut conn &net.TcpConn, req HttpRequest, mut resp HttpResponse, app &App) ! {
	mut out := ''
	out += 'HTTP/1.1 ${resp.status} ${status_text(resp.status)}\r\n'
	mut has_content_length := false
	for k, v in resp.headers {
		out += '${k}: ${v}\r\n'
		if k.to_lower() == 'content-length' {
			has_content_length = true
		}
	}
	if !has_content_length {
		out += 'Content-Length: ${resp.body.len}\r\n'
	}
	keep_alive := should_keep_alive(req)
	out += if keep_alive { 'Connection: keep-alive\r\n' } else { 'Connection: close\r\n' }
	out += '\r\n'
	conn.write(out.bytes())!
	if resp.body.len > 0 {
		conn.write(resp.body)!
	}
}

pub fn status_text(status int) string {
	return match status {
		200 { 'OK' }
		201 { 'Created' }
		202 { 'Accepted' }
		204 { 'No Content' }
		301 { 'Moved Permanently' }
		302 { 'Found' }
		303 { 'See Other' }
		307 { 'Temporary Redirect' }
		308 { 'Permanent Redirect' }
		400 { 'Bad Request' }
		401 { 'Unauthorized' }
		403 { 'Forbidden' }
		404 { 'Not Found' }
		405 { 'Method Not Allowed' }
		409 { 'Conflict' }
		413 { 'Payload Too Large' }
		415 { 'Unsupported Media Type' }
		429 { 'Too Many Requests' }
		500 { 'Internal Server Error' }
		502 { 'Bad Gateway' }
		503 { 'Service Unavailable' }
		504 { 'Gateway Timeout' }
		else { 'Unknown' }
	}
}

fn read_line(mut conn &net.TcpConn) !string {
	mut buf := []u8{}
	mut one := []u8{len: 1}
	for {
		n := conn.read(mut one)!
		if n == 0 {
			return error('connection closed')
		}
		buf << one[0]
		if buf.len >= 2 && buf[buf.len - 2] == `\r` && buf[buf.len - 1] == `\n` {
			return buf[..buf.len - 2].bytestr()
		}
		if buf.len > 65536 {
			return error('header line too long')
		}
	}
	return error('connection closed')
}

fn read_request(mut conn &net.TcpConn) !HttpRequest {
	request_line := read_line(mut conn) or { return HttpRequest{} }
	if request_line == '' {
		return HttpRequest{}
	}
	parts := request_line.fields()
	if parts.len < 3 {
		return HttpRequest{}
	}
	method := parts[0]
	target := parts[1]
	http_version := parts[2]

	mut headers := map[string]string{}
	for {
		line := read_line(mut conn) or { break }
		if line == '' {
			break
		}
		colon := line.index(':') or { continue }
		key := line[..colon].trim_space().to_lower()
		val := line[colon + 1..].trim_space()
		if key == 'cookie' {
			existing := headers[key] or { '' }
			headers[key] = if existing == '' { val } else { existing + '; ' + val }
		} else {
			headers[key] = val
		}
	}

	mut path := target
	mut query := map[string]string{}
	if qidx := target.index('?') {
		path = target[..qidx]
		query = parse_query_string(target[qidx + 1..])
	}

	mut body := []u8{}
	content_length := headers['content-length'] or { '' }
	if content_length != '' {
		length := parse_int(content_length) or { 0 }
		if length > 0 {
			if length > 100 * 1024 * 1024 {
				return error('request body too large')
			}
			body = read_exact(mut conn, length) or { return error('failed reading body') }
		}
	} else if headers['transfer-encoding'] or { '' }.to_lower().contains('chunked') {
		body = read_chunked_body(mut conn) or { return error('failed reading chunked body') }
	}

	mut form := map[string]string{}
	mut files := []HttpUploadFile{}
	content_type := headers['content-type'] or { '' }
	if content_type.to_lower().starts_with('multipart/form-data') {
		boundary := extract_boundary(content_type)
		if boundary != '' {
			form, files = parse_multipart(body, boundary)
		}
	} else if content_type.to_lower().starts_with('application/x-www-form-urlencoded') {
		form = parse_query_string(body.bytestr())
	}

	mut client_host := 'unknown'
	if addr := conn.peer_addr() {
		client_host = addr.str()
	}
	return HttpRequest{
		method: method
		path: path
		raw_target: target
		http_version: http_version
		headers: headers
		query: query
		body: body
		client_host: client_host
		form: form
		files: files
	}
}

fn read_exact(mut conn &net.TcpConn, n int) ![]u8 {
	mut out := []u8{cap: n}
	mut remaining := n
	for remaining > 0 {
		mut chunk := []u8{len: remaining}
		got := conn.read(mut chunk) or { return error('socket read failed') }
		if got == 0 {
			return error('connection closed while reading body')
		}
		out << chunk[..got]
		remaining -= got
	}
	return out
}

fn read_chunked_body(mut conn &net.TcpConn) ![]u8 {
	mut out := []u8{}
	for {
		line := read_line(mut conn) or { return error('bad chunk') }
		size_str := line.split(';')[0].trim_space()
		size := parse_hex_int(size_str) or { return error('bad chunk size') }
		if size == 0 {
			read_line(mut conn) or {}
			break
		}
		chunk := read_exact(mut conn, size) or { return error('bad chunk data') }
		out << chunk
		read_line(mut conn) or {}
	}
	return out
}

fn extract_boundary(content_type string) string {
	for part in content_type.split(';') {
		trimmed := part.trim_space()
		if trimmed.starts_with('boundary=') {
			mut val := trimmed['boundary='.len..]
			val = val.trim('"')
			return val
		}
	}
	return ''
}

fn parse_multipart(body []u8, boundary string) (map[string]string, []HttpUploadFile) {
	mut form := map[string]string{}
	mut files := []HttpUploadFile{}
	delimiter := '--' + boundary
	body_str := body.bytestr()
	mut pos := 0
	for {
		start := body_str.index_after(delimiter, pos) or { break }
		line_end := body_str.index_after('\r\n', start) or { break }
		header_start := line_end + 2
		if body_str[header_start..].starts_with('--') {
			break
		}
		part_end := body_str.index_after('\r\n' + delimiter, header_start) or { break }
		part := body_str[header_start..part_end]
		parse_multipart_part(part, mut form, mut files)
		pos = part_end + 2
	}
	return form, files
}

fn parse_multipart_part(part string, mut form map[string]string, mut files []HttpUploadFile) {
	sep := part.index('\r\n\r\n') or { return }
	header_block := part[..sep]
	content := part[sep + 4..]
	mut name := ''
	mut filename := ''
	mut content_type := 'application/octet-stream'
	for line in header_block.split('\r\n') {
		colon := line.index(':') or { continue }
		key := line[..colon].trim_space().to_lower()
		val := line[colon + 1..].trim_space()
		if key == 'content-disposition' {
			for seg in val.split(';') {
				trimmed := seg.trim_space()
				if trimmed.starts_with('name=') {
					name = trimmed['name='.len..].trim('"')
				} else if trimmed.starts_with('filename=') {
					filename = trimmed['filename='.len..].trim('"')
				}
			}
		} else if key == 'content-type' {
			content_type = val
		}
	}
	if filename != '' {
		files << HttpUploadFile{
			filename: filename
			content_type: content_type
			data: content.bytes()
		}
	} else {
		form[name] = content
	}
}

// ---------------------------------------------------------------------------
// WebSocket server (RFC 6455)
// ---------------------------------------------------------------------------

pub struct WsConn {
mut:
	conn   &net.TcpConn = unsafe { nil }
	closed bool
}

pub struct WsMsg {
pub:
	opcode int
	text   string
	data   []u8
}

fn accept_websocket(mut conn &net.TcpConn, req HttpRequest) !&WsConn {
	key := req.header('sec-websocket-key')
	if key == '' {
		return error('missing Sec-WebSocket-Key')
	}
	accept_value := ws_accept_key(key)
	mut resp := 'HTTP/1.1 101 Switching Protocols\r\n'
	resp += 'Upgrade: websocket\r\n'
	resp += 'Connection: Upgrade\r\n'
	resp += 'Sec-WebSocket-Accept: ${accept_value}\r\n\r\n'
	conn.write(resp.bytes())!
	return &WsConn{conn: conn}
}

fn ws_accept_key(key string) string {
	combined := key + '258EAFA5-E914-47DA-95CA-C5AB0DC85B11'
	digest := sha1.sum(combined.bytes())
	return base64.encode(digest)
}

pub fn (mut c WsConn) send_text(s string) ! {
	c.send_frame(0x1, s.bytes())!
}

pub fn (mut c WsConn) send_json(v map[string]json2.Any) ! {
	c.send_text(encode(v))!
}

pub fn (mut c WsConn) send_close(code int) ! {
	mut payload := []u8{len: 2}
	payload[0] = u8((code >> 8) & 0xff)
	payload[1] = u8(code & 0xff)
	c.send_frame(0x8, payload)!
}

pub fn (mut c WsConn) close() {
	c.closed = true
	c.conn.close() or {}
}

pub fn (mut c WsConn) send_frame(opcode int, payload []u8) ! {
	mut header := []u8{}
	header << u8(0x80 | (opcode & 0x0f))
	length := payload.len
	if length < 126 {
		header << u8(length)
	} else if length < 65536 {
		header << 126
		header << u8((length >> 8) & 0xff)
		header << u8(length & 0xff)
	} else {
		header << 127
		for i := 7; i >= 0; i-- {
			header << u8((u64(length) >> (8 * i)) & 0xff)
		}
	}
	c.conn.write(header)!
	if length > 0 {
		c.conn.write(payload)!
	}
}

pub fn (mut c WsConn) read_msg() !WsMsg {
	mut first := []u8{len: 2}
	n := c.conn.read(mut first)!
	if n < 2 {
		return error('websocket closed')
	}
	opcode := int(first[0] & 0x0f)
	masked := (first[1] & 0x80) != 0
	mut length := int(first[1] & 0x7f)
	if length == 126 {
		mut ext := []u8{len: 2}
		c.conn.read(mut ext)!
		length = (int(ext[0]) << 8) | int(ext[1])
	} else if length == 127 {
		mut ext := []u8{len: 8}
		c.conn.read(mut ext)!
		length = 0
		for i in 0 .. 8 {
			length = length << 8 | int(ext[i])
		}
	}
	mut mask_key := []u8{}
	if masked {
		mask_key = []u8{len: 4}
		c.conn.read(mut mask_key)!
	}
	mut payload := read_exact(mut c.conn, length) or { return error('websocket read failed') }
	if masked {
		for i in 0 .. payload.len {
			payload[i] = payload[i] ^ mask_key[i % 4]
		}
	}
	match opcode {
		0x8 {
			c.closed = true
			return error('websocket closed by peer')
		}
		0x9 {
			c.send_frame(0xA, payload)!
			return c.read_msg()
		}
		0xA { return c.read_msg() }
		0x1, 0x2 {
			return WsMsg{opcode: opcode, text: payload.bytestr(), data: payload}
		}
		else {
			return c.read_msg()
		}
	}
}

// ---------------------------------------------------------------------------
// Background tasks
// ---------------------------------------------------------------------------

pub struct BgTask {
pub:
	f fn ()
}

pub struct Background {
mut:
	queue   chan BgTask
	workers int
	started bool
}

fn bg_worker(b &Background) {
	for {
		task := <-b.queue
		task.f()
	}
}

pub fn new_background(workers int) &Background {
	return &Background{
		queue: chan BgTask{cap: 1024}
		workers: workers
	}
}

pub fn (mut b Background) start() {
	if b.started {
		return
	}
	b.started = true
	for _ in 0 .. b.workers {
		spawn bg_worker(b)
	}
}

pub fn (mut b Background) add(f fn ()) {
	if !b.started {
		b.start()
	}
	b.queue <- BgTask{f: f}
}

pub fn http_get_bytes(url string, headers map[string]string, timeout_seconds int) !http.Response {
	mut req := http.new_request(http.Method.get, url, '')
	for k, v in headers {
		req.add_custom_header(k, v)!
	}
	req.read_timeout = i64(timeout_seconds) * time.second
	req.write_timeout = i64(timeout_seconds) * time.second
	return req.do()!
}

pub fn http_post_json(url string, payload map[string]json2.Any, headers map[string]string, timeout_seconds int) !http.Response {
	body := encode(payload)
	mut req := http.new_request(http.Method.post, url, body)
	req.add_custom_header('Content-Type', 'application/json')!
	for k, v in headers {
		req.add_custom_header(k, v)!
	}
	req.read_timeout = i64(timeout_seconds) * time.second
	req.write_timeout = i64(timeout_seconds) * time.second
	return req.do()!
}
