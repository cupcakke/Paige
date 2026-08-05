@[has_globals]
module vsupport

import db.redis
import net
import json2
import time

struct RedisHolder {
mut:
	db         redis.DB
	connected  bool
	connecting bool
}

__global redis_holder RedisHolder
__global redis_url_global string
__global redis_max_conns int

pub fn redis_configure(url string, max_connections int) {
	redis_url_global = url
	redis_max_conns = max_connections
	if redis_max_conns == 0 {
		redis_max_conns = 50
	}
}

pub fn redis_enabled() bool {
	return redis_url_global != ''
}

fn redis_connect() ! {
	if redis_holder.connected || redis_holder.connecting {
		return
	}
	redis_holder.connecting = true
	defer {
		redis_holder.connecting = false
	}
	if redis_url_global == '' {
		return error('Redis is not configured. Set REDIS_URL to enable distributed rate limiting, task queues, and real-time event delivery.')
	}
	config := parse_redis_url(redis_url_global)!
	db := redis.connect(config)!
	redis_holder.db = db
	redis_holder.connected = true
}

fn parse_redis_url(url string) !redis.Config {
	mut rest := url
	if rest.starts_with('redis://') {
		rest = rest['redis://'.len..]
	} else if rest.starts_with('rediss://') {
		rest = rest['rediss://'.len..]
	} else {
		return error('unsupported redis url: ${url}')
	}
	mut config := redis.Config{}
	at := rest.last_index('@') or { -1 }
	if at >= 0 {
		userinfo := rest[..at]
		rest = rest[at + 1..]
		colon := userinfo.index(':') or { -1 }
		if colon >= 0 {
			config.password = url_decode(userinfo[colon + 1..])
		}
	}
	slash := rest.index('/') or { -1 }
	mut hostport := rest
	if slash >= 0 {
		hostport = rest[..slash]
	}
	colon := hostport.last_index(':') or { -1 }
	if colon >= 0 {
		config.host = hostport[..colon]
		config.port = u16(parse_int(hostport[colon + 1..]) or { 6379 })
	} else {
		config.host = hostport
	}
	return config
}

pub fn get_redis() !&redis.DB {
	if !redis_holder.connected {
		redis_connect()!
	}
	return &redis_holder.db
}

pub fn redis_close() {
	if redis_holder.connected {
		redis_holder.db.close() or {}
	}
	redis_holder.connected = false
}

pub fn redis_ping() bool {
	if !redis_enabled() {
		return true
	}
	mut db := get_redis() or { return false }
	db.ping() or { return false }
	return true
}

pub fn redis_set(key string, value string, ex_seconds int) ! {
	mut db := get_redis()!
	if ex_seconds > 0 {
		db.cmd('SET', key, value, 'EX', '${ex_seconds}')!
	} else {
		db.cmd('SET', key, value)!
	}
}

pub fn redis_get(key string) !string {
	mut db := get_redis()!
	val := db.cmd('GET', key)!
	match val {
		string { return val }
		redis.RedisNull { return error('key not found') }
		else { return error('unexpected redis response') }
	}
}

pub fn redis_get_opt(key string) ![]string {
	mut db := get_redis()!
	val := db.cmd('GET', key)!
	match val {
		string { return [val] }
		redis.RedisNull { return []string{} }
		else { return error('unexpected redis response') }
	}
}

pub fn redis_incr(key string) !i64 {
	mut db := get_redis()!
	val := db.cmd('INCR', key)!
	match val {
		i64 { return val }
		string { return parse_i64(val) or { 0 } }
		else { return error('unexpected redis response') }
	}
}

pub fn redis_incrby(key string, amount i64) !i64 {
	mut db := get_redis()!
	val := db.cmd('INCRBY', key, '${amount}')!
	match val {
		i64 { return val }
		string { return parse_i64(val) or { 0 } }
		else { return error('unexpected redis response') }
	}
}

pub fn redis_expire(key string, seconds int) ! {
	mut db := get_redis()!
	db.cmd('EXPIRE', key, '${seconds}')!
}

pub fn redis_delete(keys []string) ! {
	if keys.len == 0 {
		return
	}
	mut db := get_redis()!
	mut args := ['DEL']
	for k in keys {
		args << k
	}
	db.cmd(...args)!
}

pub fn redis_llen(key string) !i64 {
	mut db := get_redis()!
	val := db.cmd('LLEN', key)!
	match val {
		i64 { return val }
		string { return parse_i64(val) or { 0 } }
		else { return 0 }
	}
}

pub fn redis_rpush(key string, value string) ! {
	mut db := get_redis()!
	db.cmd('RPUSH', key, value)!
}

pub fn redis_publish(channel string, payload string) ! {
	mut db := get_redis()!
	db.cmd('PUBLISH', channel, payload)!
}

pub fn redis_publish_json(channel string, message json2.Any) ! {
	payload := json_to_string(message)
	redis_publish(channel, payload)!
}

pub fn redis_blpop(key string, timeout_seconds int) ![]string {
	mut db := get_redis()!
	val := db.cmd('BLPOP', key, '${timeout_seconds}')!
	match val {
		[]redis.RedisValue {
			if val.len == 2 {
				second := val[1]
				match second {
					string { return [second] }
					else { return []string{} }
				}
			}
			return []string{}
		}
		redis.RedisNull { return []string{} }
		else { return []string{} }
	}
}

pub fn redis_acquire_lock(name string, timeout_seconds f64, blocking_timeout_seconds f64) !&RedisLock {
	key := 'lock:' + name
	token := uuid_hex(16)
	deadline := monotonic_ms() + i64(blocking_timeout_seconds * 1000)
	px := int(timeout_seconds * 1000)
	mut db := get_redis()!
	for {
		val := db.cmd('SET', key, token, 'NX', 'PX', '${px}')!
		match val {
			string {
				return &RedisLock{key: key, token: token, held: true}
			}
			redis.RedisNull {
				if monotonic_ms() >= deadline {
					return error('Could not acquire distributed lock for key: ${name}')
				}
				time.sleep(50 * time.millisecond)
			}
			else {
				return &RedisLock{key: key, token: token, held: true}
			}
		}
	}
	return error('Could not acquire distributed lock for key: ${name}')
}

pub struct RedisLock {
mut:
	key   string
	token string
	held  bool
}

pub fn (mut l RedisLock) release() {
	if !l.held {
		return
	}
	mut db := get_redis() or { return }
	// compare-and-delete via Lua for atomicity
	lua := "if redis.call('get', KEYS[1]) == ARGV[1] then return redis.call('del', KEYS[1]) else return 0 end"
	db.cmd('EVAL', lua, '1', l.key, l.token) or {}
	l.held = false
}

// ---------------------------------------------------------------------------
// Dedicated RESP subscriber (blocking reads on its own socket)
// ---------------------------------------------------------------------------

pub struct RedisSubscriber {
mut:
	conn     &net.TcpConn = unsafe { nil }
	channel  string
	started  bool
	messages chan string
}

pub fn redis_subscribe(channel string) !&RedisSubscriber {
	mut sub := &RedisSubscriber{channel: channel}
	config := parse_redis_url(redis_url_global)!
	sub.conn = net.dial_tcp('${config.host}:${config.port}')!
	if config.password != '' {
		sub.send_command(['AUTH', config.password])!
		sub.read_reply()!
	}
	sub.send_command(['SUBSCRIBE', channel])!
	sub.read_reply()!
	sub.started = true
	sub.messages = chan string{cap: 64}
	spawn sub.read_loop()
	return sub
}

fn (mut s RedisSubscriber) send_command(args []string) ! {
	mut out := '*${args.len}\r\n'
	for a in args {
		out += '$${a.len}\r\n${a}\r\n'
	}
	s.conn.write(out.bytes())!
}

fn (mut s RedisSubscriber) read_reply() !string {
	return read_resp_line(s.conn)
}

fn read_resp_line(conn &net.TcpConn) !string {
	mut buf := []u8{}
	mut one := []u8{len: 1}
	for {
		n := conn.read(mut one) or { return error('redis connection closed') }
		if n == 0 {
			return error('redis connection closed')
		}
		buf << one[0]
		if buf.len >= 2 && buf[buf.len - 2] == `\r` && buf[buf.len - 1] == `\n` {
			return buf[..buf.len - 2].bytestr()
		}
		if buf.len > 1024 * 1024 {
			return error('redis reply line too long')
		}
	}
	return error('redis connection closed')
}

fn (mut s RedisSubscriber) read_loop() {
	for {
		line := read_resp_line(s.conn) or { break }
		if line.len == 0 {
			continue
		}
		match line[0] {
			`+`, `-`, `:` {
				continue
			}
			`$` {
				len_str := line[1..].trim_space()
				length := parse_int(len_str) or { 0 }
				if length < 0 {
					continue
				}
				mut data := []u8{len: length + 2}
				s.conn.read(mut data) or { break }
				// fallthrough to next message; payload handled below
				_ := data
			}
			`*` {
				count := parse_int(line[1..].trim_space()) or { 0 }
				if count == 0 {
					continue
				}
				mut kind := ''
				mut payload := ''
				for _ in 0 .. count {
					sub := read_resp_line(s.conn) or { break }
					if sub.len == 0 {
						continue
					}
					if sub[0] == `$` {
						length := parse_int(sub[1..].trim_space()) or { 0 }
						mut data := []u8{len: length + 2}
						s.conn.read(mut data) or { break }
						payload = data[..length].bytestr()
					} else if sub[0] == `+` {
						kind = sub[1..]
					}
				}
				if kind == 'message' {
					s.messages <- payload
				}
			}
			else {
				continue
			}
		}
	}
	s.started = false
}

pub fn (mut s RedisSubscriber) next_message(timeout_ms int) ![]string {
	select {
		msg := <-s.messages {
			return [msg]
		}
		time.Duration(timeout_ms) * time.millisecond {
			return []string{}
		}
	}
	return []string{}
}

pub fn (mut s RedisSubscriber) close() {
	s.conn.close() or {}
}
