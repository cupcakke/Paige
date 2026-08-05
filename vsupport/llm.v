module vsupport

import net.http
import json2
import time

pub struct HttpJsonClient {
pub:
	base_url   string
	headers    map[string]string
	timeout_s  int
	keep_alive bool
}

pub struct HttpJsonResp {
pub:
	status int
	body   json2.Any
	text   string
}

pub fn new_http_json_client(base_url string, headers map[string]string, timeout_s int) &HttpJsonClient {
	return &HttpJsonClient{
		base_url: base_url
		headers: headers
		timeout_s: timeout_s
	}
}

fn (c &HttpJsonClient) request(method string, path string, payload string) !HttpJsonResp {
	url := if path.starts_with('http://') || path.starts_with('https://') {
		path
	} else {
		c.base_url.trim_right('/') + '/' + path.trim_left('/')
	}
	mut req := http.new_request(method_from_str(method), url, payload)
	for k, v in c.headers {
		req.add_custom_header(k, v)!
	}
	if payload != '' {
		req.add_custom_header('Content-Type', 'application/json')!
	}
	req.read_timeout = i64(c.timeout_s) * time.second
	req.write_timeout = i64(c.timeout_s) * time.second
	resp := req.do()!
	body := resp.body
	decoded := json2.decode[json2.Any](body) or { json2.Any(json2.Null{}) }
	return HttpJsonResp{
		status: resp.status_code
		body: decoded
		text: body
	}
}

pub fn (c &HttpJsonClient) post_json(path string, payload map[string]json2.Any) !HttpJsonResp {
	return c.request('POST', path, encode(payload))
}

pub fn (c &HttpJsonClient) get(path string) !HttpJsonResp {
	return c.request('GET', path, '')
}

fn method_from_str(m string) http.Method {
	return match m {
		'POST' { http.Method.post }
		'PUT' { http.Method.put }
		'DELETE' { http.Method.delete }
		'HEAD' { http.Method.head }
		'PATCH' { http.Method.patch }
		else { http.Method.get }
	}
}

// fetch_sse_lines performs a POST and returns the full SSE body split into
// data lines. The provider stream is buffered and yielded line by line,
// preserving the semantics of the streaming endpoint.
pub fn (c &HttpJsonClient) post_sse(path string, payload map[string]json2.Any) ![]string {
	resp := c.post_json(path, payload)!
	if resp.status != 200 {
		return error('HTTP ${resp.status}: ${resp.text}')
	}
	mut lines := []string{}
	for line in resp.text.split_into_lines() {
		trimmed := line.trim_space()
		if trimmed == '' {
			continue
		}
		if trimmed.starts_with('data:') {
			data := trimmed['data:'.len..].trim_space()
			if data == '[DONE]' {
				break
			}
			lines << data
		}
	}
	return lines
}
