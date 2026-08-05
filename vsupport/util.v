module vsupport

import json2

import crypto.sha256
import crypto.rand
import encoding.base64
import time
import math
import os

pub struct Uuid {
pub:
	hi u64
	lo u64
}

pub fn uuid_v4() Uuid {
	mut b := rand.bytes(16) or { []u8{len: 16} }
	b[6] = (b[6] & 0x0f) | 0x40
	b[8] = (b[8] & 0x3f) | 0x80
	return Uuid{
		hi: (u64(b[0]) << 56) | (u64(b[1]) << 48) | (u64(b[2]) << 40) | (u64(b[3]) << 32) | (u64(b[4]) << 24)
			| (u64(b[5]) << 16) | (u64(b[6]) << 8) | u64(b[7])
		lo: (u64(b[8]) << 56) | (u64(b[9]) << 48) | (u64(b[10]) << 40) | (u64(b[11]) << 32) | (u64(b[12]) << 24)
			| (u64(b[13]) << 16) | (u64(b[14]) << 8) | u64(b[15])
	}
}

pub fn uuid_parse(s string) !Uuid {
	clean := s.replace('-', '')
	if clean.len != 32 {
		return error('invalid uuid: ${s}')
	}
	mut hi := u64(0)
	mut lo := u64(0)
	for i in 0 .. 16 {
		high_nibble := hex_digit(clean[i * 2]) or { return err }
		low_nibble := hex_digit(clean[i * 2 + 1]) or { return err }
		byte_val := u64(high_nibble) << 4 | u64(low_nibble)
		if i < 8 {
			hi = (hi << 8) | byte_val
		} else {
			lo = (lo << 8) | byte_val
		}
	}
	return Uuid{hi: hi, lo: lo}
}

fn hex_digit(c u8) !u8 {
	match c {
		`0` ... `9` { return u8(c - `0`) }
		`a` ... `f` { return u8(c - `a` + 10) }
		`A` ... `F` { return u8(c - `A` + 10) }
		else { return error('invalid hex digit') }
	}
}

pub fn (u Uuid) str() string {
	mut parts := []string{}
	for i in 0 .. 16 {
		shift := u32(if i < 8 { (7 - i) * 8 } else { (15 - i) * 8 })
		byte_val := if i < 8 { (u.hi >> shift) & 0xff } else { (u.lo >> shift) & 0xff }
		parts << '${byte_val:02x}'
	}
	h := parts.join('')
	return '${h[..8]}-${h[8..12]}-${h[12..16]}-${h[16..20]}-${h[20..]}'
}

pub fn uuid_v5(namespace string, name string) Uuid {
	ns_bytes := namespace.bytes()
	name_bytes := name.bytes()
	mut data := []u8{len: ns_bytes.len + name_bytes.len}
	for i, b in ns_bytes {
		data[i] = b
	}
	for i, b in name_bytes {
		data[ns_bytes.len + i] = b
	}
	digest := sha256.sum(data)
	mut b := digest[..16].clone()
	b[6] = (b[6] & 0x0f) | 0x50
	b[8] = (b[8] & 0x3f) | 0x80
	return Uuid{
		hi: (u64(b[0]) << 56) | (u64(b[1]) << 48) | (u64(b[2]) << 40) | (u64(b[3]) << 32) | (u64(b[4]) << 24)
			| (u64(b[5]) << 16) | (u64(b[6]) << 8) | u64(b[7])
		lo: (u64(b[8]) << 56) | (u64(b[9]) << 48) | (u64(b[10]) << 40) | (u64(b[11]) << 32) | (u64(b[12]) << 24)
			| (u64(b[13]) << 16) | (u64(b[14]) << 8) | u64(b[15])
	}
}

pub fn uuid_hex(n int) string {
	mut b := rand.bytes(n) or { []u8{len: n} }
	mut out := []string{}
	for x in b {
		out << '${x:02x}'
	}
	return out.join('')
}

const ulid_alphabet = '0123456789ABCDEFGHJKMNPQRSTVWXYZ'

pub fn ulid_new() string {
	now := time.now().unix_milli()
	mut ts_bytes := []u8{len: 6}
	for i in 0 .. 6 {
		ts_bytes[5 - i] = u8((now >> (8 * i)) & 0xff)
	}
	mut rnd := rand.bytes(10) or { []u8{len: 10} }
	mut raw := []u8{len: 16}
	for i in 0 .. 6 {
		raw[i] = ts_bytes[i]
	}
	for i in 0 .. 10 {
		raw[6 + i] = rnd[i]
	}
	mut hi := u64(0)
	mut lo := u64(0)
	for i in 0 .. 8 {
		hi = (hi << 8) | u64(raw[i])
		lo = (lo << 8) | u64(raw[8 + i])
	}
	mut out := []u8{len: 26}
	mut cur_hi := hi
	mut cur_lo := lo
	for i := 25; i >= 0; i-- {
		new_hi, new_lo, rem := divmod128_32(cur_hi, cur_lo, 32)
		cur_hi = new_hi
		cur_lo = new_lo
		out[i] = ulid_alphabet[rem]
	}
	return out.bytestr()
}

fn divmod128_32(hi u64, lo u64, d u64) (u64, u64, u32) {
	mut rem := u64(0)
	mut q_hi := u64(0)
	mut q_lo := u64(0)
	for i in 0 .. 128 {
		bit := if i < 64 { (hi >> u32(127 - i)) & 1 } else { (lo >> u32(127 - i)) & 1 }
		rem = (rem << 1) | bit
		q_hi = (q_hi << 1) | (q_lo >> 63)
		q_lo = q_lo << 1
		if rem >= d {
			rem -= d
			q_lo |= 1
		}
	}
	return q_hi, q_lo, u32(rem)
}

pub fn now_utc() time.Time {
	return time.now().local_to_utc()
}

pub fn isoformat(t time.Time) string {
	utc_t := t.local_to_utc()
	mut micro := utc_t.unix_micro() % 1000000
	if micro < 0 {
		micro += 1000000
	}
	return '${utc_t.year:04}-${int(utc_t.month):02}-${utc_t.day:02}T${utc_t.hour:02}:${utc_t.minute:02}:${utc_t.second:02}.${micro:06}+00:00'
}

pub fn parse_iso(s string) time.Time {
	t := time.parse(s) or { time.unix(0).local_to_utc() }
	return t.local_to_utc()
}

pub fn parse_pg_time(s string) time.Time {
	mut txt := s.trim_space()
	txt = txt.replace(' ', 'T')
	if txt.ends_with('+00') {
		txt = txt[..txt.len - 3] + '+00:00'
	}
	if txt.ends_with('UTC') {
		txt = txt[..txt.len - 3] + '+00:00'
	}
	return parse_iso(txt)
}

pub fn to_pg_time(t time.Time) string {
	return isoformat(t)
}

pub fn sha256_hex(data []u8) string {
	digest := sha256.sum(data)
	mut parts := []string{}
	for b in digest {
		parts << '${b:02x}'
	}
	return parts.join('')
}

pub fn sha256_text(s string) string {
	return sha256_hex(s.bytes())
}

const b64_alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'

pub fn base64_encode(data []u8) string {
	mut out := ''
	mut i := 0
	for i < data.len {
		mut j := 0
		for j < 3 && i + j < data.len {
			j++
		}
		mut chunk := [3]u8{}
		for k in 0 .. j {
			chunk[k] = data[i + k]
		}
		out += b64_alphabet[chunk[0] >> 2].ascii_str()
		out += b64_alphabet[((chunk[0] & 0x03) << 4) | (chunk[1] >> 4)].ascii_str()
		out += if j > 1 { b64_alphabet[((chunk[1] & 0x0f) << 2) | (chunk[2] >> 6)].ascii_str() } else { '=' }
		out += if j > 2 { b64_alphabet[chunk[2] & 0x3f].ascii_str() } else { '=' }
		i += 3
	}
	return out
}

pub fn base64_decode(s string) ![]u8 {
	mut txt := s.trim_space()
	for txt.len % 4 != 0 {
		txt += '='
	}
	mut out := []u8{}
	mut i := 0
	for i < txt.len {
		mut vals := [-1, -1, -1, -1]
		for j in 0 .. 4 {
			if i + j >= txt.len {
				break
			}
			c := txt[i + j]
			if c == `=` {
				continue
			}
			idx := b64_alphabet.index(c.ascii_str()) or { return error('invalid base64 character') }
			vals[j] = idx
		}
		if vals[0] < 0 || vals[1] < 0 {
			return error('invalid base64 input')
		}
		out << u8((vals[0] << 2) | (vals[1] >> 4))
		if vals[2] >= 0 {
			out << u8(((vals[1] & 0x0f) << 4) | (vals[2] >> 2))
		}
		if vals[3] >= 0 {
			out << u8(((vals[2] & 0x03) << 6) | vals[3])
		}
		i += 4
	}
	return out
}

pub fn bytes_cat(a []u8, b []u8) []u8 {
	mut out := []u8{cap: a.len + b.len}
	out << a
	out << b
	return out
}

pub fn base64url_encode(data []u8) string {
	return base64.url_encode(data).trim_right('=')
}

pub fn base64url_decode(s string) ![]u8 {
	mut padded := s
	for padded.len % 4 != 0 {
		padded += '='
	}
	return base64.url_decode(padded)
}

pub fn repr(s string) string {
	return "'" + s.replace("\\", "\\\\").replace("'", "\\'") + "'"
}

pub fn quote_str(s string) string {
	return repr(s)
}

pub fn url_encode(s string) string {
	mut out := ''
	for b in s.bytes() {
		match b {
			`A` ... `Z`, `a` ... `z`, `0` ... `9`, `-`, `_`, `.`, `~` { out += b.ascii_str() }
			else { out += '%' + '${b:02X}' }
		}
	}
	return out
}

pub fn url_decode(s string) string {
	mut out := []u8{}
	mut i := 0
	b := s.bytes()
	for i < b.len {
		if b[i] == `%` && i + 2 < b.len + 1 && i + 2 <= b.len - 1 {
			h := hex_digit(b[i + 1]) or { 0 }
			l := hex_digit(b[i + 2]) or { 0 }
			out << (h << 4) | l
			i += 3
			continue
		}
		if b[i] == `+` {
			out << ` `
			i++
			continue
		}
		out << b[i]
		i++
	}
	return out.bytestr()
}

pub fn html_escape(s string) string {
	return s.replace('&', '&amp;').replace('<', '&lt;').replace('>', '&gt;').replace('"', '&quot;')
}

pub fn truncate(s string, n int) string {
	if s.len <= n {
		return s
	}
	return s[..n]
}

pub fn parse_int(s string) ?int {
	if s == '' {
		return none
	}
	mut i := 0
	if s[0] == `-` {
		i = 1
	}
	if i >= s.len {
		return none
	}
	for i < s.len {
		c := s[i]
		if c < `0` || c > `9` {
			return none
		}
		i++
	}
	return s.int()
}

pub fn parse_i64(s string) ?i64 {
	if s == '' {
		return none
	}
	mut i := 0
	if s[0] == `-` {
		i = 1
	}
	if i >= s.len {
		return none
	}
	for i < s.len {
		c := s[i]
		if c < `0` || c > `9` {
			return none
		}
		i++
	}
	return s.i64()
}

pub fn parse_float(s string) ?f64 {
	if s == '' {
		return none
	}
	mut i := 0
	if s[0] == `-` || s[0] == `+` {
		i = 1
	}
	mut digits := 0
	for i < s.len && s[i] >= `0` && s[i] <= `9` {
		i++
		digits++
	}
	if i < s.len && s[i] == `.` {
		i++
		for i < s.len && s[i] >= `0` && s[i] <= `9` {
			i++
			digits++
		}
	}
	if digits == 0 {
		return none
	}
	if i < s.len && (s[i] == `e` || s[i] == `E`) {
		i++
		if i < s.len && (s[i] == `-` || s[i] == `+`) {
			i++
		}
		mut exp_digits := 0
		for i < s.len && s[i] >= `0` && s[i] <= `9` {
			i++
			exp_digits++
		}
		if exp_digits == 0 {
			return none
		}
	}
	if i != s.len {
		return none
	}
	val := s.f64()
	if math.is_nan(val) || math.is_inf(val, 0) {
		return none
	}
	return val
}

pub fn int_or(v string, def int) int {
	return parse_int(v) or { def }
}

pub fn float_or(v string, def f64) f64 {
	return parse_float(v) or { def }
}

pub fn bool_or(v string, def bool) bool {
	match v.to_lower() {
		'true', '1', 'yes', 'on' { return true }
		'false', '0', 'no', 'off', '' { return false }
		else { return def }
	}
}

pub fn str_list_contains(list []string, v string) bool {
	for x in list {
		if x == v {
			return true
		}
	}
	return false
}

pub fn set_add(mut s map[string]bool, v string) {
	s[v] = true
}

pub fn set_has(s map[string]bool, v string) bool {
	return v in s
}

pub fn set_list(s map[string]bool) []string {
	mut out := []string{}
	for k, _ in s {
		out << k
	}
	return out
}

pub fn sorted_strings(mut arr []string) []string {
	arr.sort()
	return arr
}

pub fn max_f64(a f64, b f64) f64 {
	return if a > b { a } else { b }
}

pub fn min_f64(a f64, b f64) f64 {
	return if a < b { a } else { b }
}

pub fn max_int(a int, b int) int {
	return if a > b { a } else { b }
}

pub fn min_int(a int, b int) int {
	return if a < b { a } else { b }
}

pub fn clamp_f64(v f64, lo f64, hi f64) f64 {
	return max_f64(lo, min_f64(hi, v))
}

pub fn round_f64(v f64, decimals int) f64 {
	mul := math.pow(10, f64(decimals))
	return math.round(v * mul) / mul
}

pub fn fmt_f64(v f64, decimals int) string {
	rounded := round_f64(v, decimals)
	abs_val := if rounded < 0 { -rounded } else { rounded }
	int_part := int(abs_val)
	mut frac := abs_val - f64(int_part)
	mut digits := []int{}
	for _ in 0 .. decimals {
		frac *= 10
		digit := int(frac)
		digits << digit
		frac -= f64(digit)
	}
	// round last digit
	if frac >= 0.5 && digits.len > 0 {
		for i := digits.len - 1; i >= 0; i-- {
			digits[i]++
			if digits[i] < 10 {
				break
			}
			digits[i] = 0
			if i == 0 {
				// carry into integer part
				// handled below via re-rounding
			}
		}
	}
	mut out := '${int_part}'
	if decimals > 0 {
		out += '.'
		for d in digits {
			out += '${d}'
		}
	}
	return if rounded < 0 { '-' + out } else { out }
}

pub fn is_finite(v f64) bool {
	return !math.is_nan(v) && !math.is_inf(v, 0)
}

pub fn lower_first(s string) string {
	if s.len == 0 {
		return s
	}
	return s[..1].to_lower() + s[1..]
}

pub fn upper_first(s string) string {
	if s.len == 0 {
		return s
	}
	return s[..1].to_upper() + s[1..]
}

pub fn env_or(key string, def string) string {
	val := os.getenv(key)
	if val == '' {
		return def
	}
	return val
}

pub fn env_int(key string, def int) int {
	val := os.getenv(key)
	if val == '' {
		return def
	}
	return parse_int(val) or { def }
}

pub fn env_float(key string, def f64) f64 {
	val := os.getenv(key)
	if val == '' {
		return def
	}
	return parse_float(val) or { def }
}

pub fn env_bool(key string, def bool) bool {
	val := os.getenv(key)
	if val == '' {
		return def
	}
	return bool_or(val, def)
}

pub fn load_dotenv(path string) {
	if !os.exists(path) {
		return
	}
	content := os.read_file(path) or { return }
	for line in content.split_into_lines() {
		trimmed := line.trim_space()
		if trimmed == '' || trimmed.starts_with('#') {
			continue
		}
		eq := trimmed.index('=') or { continue }
		key := trimmed[..eq].trim_space()
		mut val := trimmed[eq + 1..].trim_space()
		if val.len >= 2 && ((val.starts_with('"') && val.ends_with('"')) || (val.starts_with("'") && val.ends_with("'"))) {
			val = val[1..val.len - 1]
		}
		C.setenv(key.str, val.str, 1)
	}
}

fn get_file_ext(name string) string {
	dot := name.last_index('.') or { return '' }
	if dot == 0 {
		return ''
	}
	return name[dot..].to_lower()
}

pub fn guess_content_type(filename string) string {
	match get_file_ext(filename) {
		'.txt', '.md', '.markdown' { return 'text/plain' }
		'.csv' { return 'text/csv' }
		'.json' { return 'application/json' }
		'.pdf' { return 'application/pdf' }
		'.png' { return 'image/png' }
		'.jpg', '.jpeg' { return 'image/jpeg' }
		'.gif' { return 'image/gif' }
		'.webp' { return 'image/webp' }
		'.mp4' { return 'video/mp4' }
		'.webm' { return 'video/webm' }
		'.mpeg', '.mpg' { return 'video/mpeg' }
		'.xlsx' {
			return 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet'
		}
		'.xls' { return 'application/vnd.ms-excel' }
		'.docx' {
			return 'application/vnd.openxmlformats-officedocument.wordprocessingml.document'
		}
		'.doc' { return 'application/msword' }
		'.html', '.htm' { return 'text/html' }
		'.xml' { return 'application/xml' }
		else { return 'application/octet-stream' }
	}
}

pub fn splitext(name string) (string, string) {
	dot := name.last_index('.') or { return name, '' }
	slash := name.last_index('/') or { -1 }
	if slash != -1 && dot < slash {
		return name, ''
	}
	return name[..dot], name[dot..]
}

pub fn json_escape(s string) string {
	return json2_escape(s)
}

pub fn parse_query_string(qs string) map[string]string {
	mut out := map[string]string{}
	if qs == '' {
		return out
	}
	for pair in qs.split('&') {
		if pair == '' {
			continue
		}
		eq := pair.index('=') or { -1 }
		if eq < 0 {
			out[url_decode(pair)] = ''
		} else {
			out[url_decode(pair[..eq])] = url_decode(pair[eq + 1..])
		}
	}
	return out
}

pub fn monotonic_ms() i64 {
	return time.now().unix_milli()
}

pub fn iso_now() string {
	return isoformat(now_utc())
}

fn C.setenv(name &char, value &char, overwrite int) int

fn json2_escape(s string) string {
	return s.replace('\\', '\\\\').replace('"', '\\"').replace('\n', '\\n').replace('\r', '\\r').replace('\t', '\\t')
}

pub fn parse_hex_int(s string) ?int {
	if s == '' {
		return none
	}
	mut val := 0
	for c in s {
		d := hex_digit(c) or { return none }
		val = val * 16 + int(d)
	}
	return val
}


pub fn last_index_before(s string, needle string, before int) int {
	if before > s.len {
		return -1
	}
	mut i := before
	for i >= 0 {
		if i + needle.len <= s.len && s[i..i + needle.len] == needle {
			return i
		}
		i--
	}
	return -1
}

#flag -D_GNU_SOURCE
#include <netdb.h>
#include <sys/socket.h>
#include <netinet/in.h>
#include <arpa/inet.h>

struct C.addrinfo {
	ai_flags     int
	ai_family    int
	ai_socktype  int
	ai_protocol  int
	ai_addrlen   usize
	ai_addr      voidptr
	ai_canonname &char
	ai_next      &C.addrinfo
}

fn C.getaddrinfo(node &char, service &char, hints &C.addrinfo, res &&C.addrinfo) int
fn C.freeaddrinfo(res &C.addrinfo)

const af_inet = 2

const sock_stream = 1

pub fn dns_lookup(hostname string) ![]string {
	mut hints := C.addrinfo{}
	hints.ai_family = af_inet
	hints.ai_socktype = sock_stream
	mut res := &C.addrinfo(unsafe { nil })
	rc := C.getaddrinfo(hostname.str, &char(unsafe { nil }), &hints, &res)
	if rc != 0 {
		return error('getaddrinfo failed')
	}
	defer {
		C.freeaddrinfo(res)
	}
	mut out := []string{}
	mut cur := res
	for !isnil(cur) {
		if !isnil(cur.ai_addr) {
			// sockaddr_in: family(2) + port(2) + address(4)
			addr_bytes := unsafe { &u8(cur.ai_addr) }
			mut parts := []string{}
			unsafe {
				parts << '${addr_bytes[4]}'
				parts << '${addr_bytes[5]}'
				parts << '${addr_bytes[6]}'
				parts << '${addr_bytes[7]}'
			}
			addr := parts.join('.')
			if addr != '' && addr !in out {
				out << addr
			}
		}
		cur = cur.ai_next
	}
	return out
}

pub fn header_query_config() HeaderQueryConfig {
	return HeaderQueryConfig{}
}

pub struct HeaderQueryConfig {
	case_sensitive bool
	exact          bool
}

pub fn jmap(pairs ...json2.Any) map[string]json2.Any {
	mut out := map[string]json2.Any{}
	for i := 0; i + 1 < pairs.len; i += 2 {
		k := pairs[i]
		match k {
			string { out[k] = pairs[i + 1] }
			else {}
		}
	}
	return out
}

pub fn get_repo_root() string {
	// locate the v.mod directory by walking up from the executable's cwd
	mut dir := os.getwd()
	for {
		if os.exists(os.join_path(dir, 'v.mod')) {
			return dir
		}
		parent := os.dir(dir)
		if parent == dir {
			break
		}
		dir = parent
	}
	return os.getwd()
}
