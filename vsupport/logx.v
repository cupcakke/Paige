@[has_globals]
module vsupport

import sync

pub enum LogLevel {
	debug
	info
	warning
	error
	critical
}

__global log_level_value int
__global log_configured bool
__global json_logs_value bool
__global log_mu sync.Mutex
__global correlation_id_global string

pub fn set_correlation_id(cid string) {
	correlation_id_global = cid
}

pub fn clear_correlation_id() {
	correlation_id_global = ''
}

pub fn get_correlation_id() string {
	return correlation_id_global
}

pub fn configure_logging(level string, json_logs bool) {
	log_level_value = match level.to_lower() {
		'debug' { 0 }
		'warning' { 2 }
		'error' { 3 }
		'critical' { 4 }
		else { 1 }
	}
	log_configured = true
	json_logs_value = json_logs
}

pub struct Logger {
pub:
	name string
}

pub fn get_logger(name string) &Logger {
	return &Logger{name: name}
}

fn log_level_int(level LogLevel) int {
	return int(level)
}

fn (l &Logger) emit(level LogLevel, level_name string, msg string, kv map[string]string) {
	mut threshold := log_level_value
	if !log_configured {
		threshold = 1
	}
	if int(level) < threshold {
		return
	}
	log_mu.lock()
	defer {
		log_mu.unlock()
	}
	now := isoformat(now_utc())
	mut parts := map[string]string{}
	for k, v in kv {
		parts[k] = v
	}
	parts['level'] = level_name
	parts['logger'] = l.name
	parts['timestamp'] = now
	cid := correlation_id_global
	if cid != '' {
		parts['correlation_id'] = cid
	}
	if json_logs_value {
		mut out := '{'
		mut first := true
		for k, v in parts {
			if !first {
				out += ','
			}
			first = false
			out += '"' + json_escape(k) + '":"' + json_escape(v) + '"'
		}
		out += ',"message":"' + json_escape(msg) + '"}'
		println(out)
	} else {
		mut out := now + ' [' + level_name.to_upper() + '] ' + l.name + ' ' + msg
		for k, v in parts {
			if k in ['level', 'logger', 'timestamp'] {
				continue
			}
			out += ' ${k}=${v}'
		}
		println(out)
	}
}

fn kv_from_pairs(pairs []string) map[string]string {
	mut m := map[string]string{}
	for i := 0; i + 1 < pairs.len; i += 2 {
		m[pairs[i]] = pairs[i + 1]
	}
	return m
}

pub fn (l &Logger) debug(msg string, kv ...string) {
	l.emit(.debug, 'debug', msg, kv_from_pairs(kv))
}

pub fn (l &Logger) info(msg string, kv ...string) {
	l.emit(.info, 'info', msg, kv_from_pairs(kv))
}

pub fn (l &Logger) warning(msg string, kv ...string) {
	l.emit(.warning, 'warning', msg, kv_from_pairs(kv))
}

pub fn (l &Logger) error(msg string, kv ...string) {
	l.emit(.error, 'error', msg, kv_from_pairs(kv))
}

pub fn (l &Logger) critical(msg string, kv ...string) {
	l.emit(.critical, 'critical', msg, kv_from_pairs(kv))
}

pub fn (l &Logger) exception(msg string, kv ...string) {
	l.emit(.error, 'error', msg, kv_from_pairs(kv))
}
