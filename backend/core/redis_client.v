module core

import vsupport
import db.redis
import json2
import time

pub fn configure_redis() {
	vsupport.redis_configure(settings().redis_url, settings().redis_max_connections)
}

pub fn get_redis() !&redis.DB {
	return vsupport.get_redis()
}

pub fn close_redis() {
	vsupport.redis_close()
}

pub fn check_redis_health() bool {
	if !settings().redis_enabled() {
		return true
	}
	return vsupport.redis_ping()
}

pub struct DistributedLock {
mut:
	inner &vsupport.RedisLock = unsafe { nil }
}

pub fn acquire_lock(name string, timeout_seconds f64, blocking_timeout_seconds f64) !&DistributedLock {
	inner := vsupport.redis_acquire_lock(name, timeout_seconds, blocking_timeout_seconds)!
	return &DistributedLock{inner: inner}
}

pub fn (mut l DistributedLock) release() {
	if !isnil(l.inner) {
		l.inner.release()
	}
}

pub fn publish(channel string, message json2.Any) ! {
	vsupport.redis_publish_json(channel, message)!
}

pub struct MessageSubscriber {
mut:
	inner &vsupport.RedisSubscriber = unsafe { nil }
}

pub fn subscribe_messages(channel string) !&MessageSubscriber {
	inner := vsupport.redis_subscribe(channel)!
	return &MessageSubscriber{inner: inner}
}

pub fn (mut s MessageSubscriber) next_message(timeout_ms int) ![]json2.Any {
	raw := s.inner.next_message(timeout_ms)!
	if raw.len == 0 {
		return []json2.Any{}
	}
	decoded := json2.decode[json2.Any](raw[0]) or { return []json2.Any{} }
	return [decoded]
}

pub fn (mut s MessageSubscriber) close() {
	if !isnil(s.inner) {
		s.inner.close()
	}
}

pub fn increment_rate_counter(key string, window_seconds int) !int {
	count := vsupport.redis_incr('ratelimit:' + key)!
	vsupport.redis_expire('ratelimit:' + key, window_seconds)!
	return int(count)
}

pub fn get_rate_count(key string) !int {
	raw := vsupport.redis_get_opt('ratelimit:' + key)!
	if raw.len == 0 {
		return 0
	}
	return vsupport.parse_int(raw[0]) or { 0 }
}

pub fn set_json(key string, value json2.Any, ex_seconds int) ! {
	payload := vsupport.json_to_string(value)
	vsupport.redis_set(key, payload, ex_seconds)!
}

pub fn get_json(key string) !json2.Any {
	raw := vsupport.redis_get_opt(key)!
	if raw.len == 0 {
		return json2.Any(json2.Null{})
	}
	return json2.decode[json2.Any](raw[0]) or { json2.Any(json2.Null{}) }
}

pub fn delete_key(key string) ! {
	vsupport.redis_delete([key])!
}

pub fn enqueue(queue_name string, item json2.Any) ! {
	payload := vsupport.json_to_string(item)
	vsupport.redis_rpush(queue_name, payload)!
}

pub fn dequeue(queue_name string, timeout_seconds int) ![]json2.Any {
	raw := vsupport.redis_blpop(queue_name, timeout_seconds)!
	if raw.len == 0 {
		return []json2.Any{}
	}
	decoded := json2.decode[json2.Any](raw[0]) or { return []json2.Any{} }
	return [decoded]
}

pub fn queue_length(queue_name string) !int {
	return int(vsupport.redis_llen(queue_name)!)
}

pub fn sleep_ms(ms int) {
	time.sleep(time.Duration(ms) * time.millisecond)
}
