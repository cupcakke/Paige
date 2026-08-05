@[has_globals]
module vsupport

import net.http
import crypto.sha256
import crypto.hmac
import encoding.base64
import time
import json2

pub struct S3Client {
pub:
	endpoint_url string
	access_key   string
	secret_key   string
	region       string
	use_ssl      bool
}

struct S3Holder {
mut:
	client    &S3Client = unsafe { nil }
	configured bool
}

__global s3_holder S3Holder

pub fn s3_configure(endpoint_url string, access_key string, secret_key string, region string, use_ssl bool) {
	s3_holder.client = &S3Client{
		endpoint_url: endpoint_url
		access_key: access_key
		secret_key: secret_key
		region: region
		use_ssl: use_ssl
	}
	s3_holder.configured = true
}

pub fn s3_client() !&S3Client {
	if !s3_holder.configured {
		return error('Object storage is not configured. Set S3_ENDPOINT_URL, S3_ACCESS_KEY_ID, and S3_SECRET_ACCESS_KEY before using file storage.')
	}
	return s3_holder.client
}

pub fn s3_enabled() bool {
	return s3_holder.configured
}

fn (c &S3Client) base_url() string {
	scheme := if c.use_ssl { 'https' } else { 'http' }
	return '${scheme}://${c.endpoint_url}'
}

fn (c &S3Client) object_url(bucket string, key string) string {
	return '${c.base_url()}/${url_encode(bucket)}/${url_encode(key)}'
}

fn (c &S3Client) bucket_url(bucket string) string {
	return '${c.base_url()}/${url_encode(bucket)}'
}

fn hmac_sha256(key []u8, data string) []u8 {
	return hmac.new(key, data.bytes(), sha256.sum, 64)
}

fn (c &S3Client) signing_key(date string) []u8 {
	k_date := hmac_sha256(('AWS4' + c.secret_key).bytes(), date)
	k_region := hmac_sha256(k_date, c.region)
	k_service := hmac_sha256(k_region, 's3')
	return hmac_sha256(k_service, 'aws4_request')
}

fn (c &S3Client) sign_request(method string, url string, headers map[string]string, payload []u8, body_hash string, now time.Time) map[string]string {
	mut signed_headers := map[string]string{}
	for k, v in headers {
		signed_headers[k.to_lower()] = v
	}
	parsed := parse_url(url)
	host := parsed.host
	signed_headers['host'] = host
	amz_date := now.custom_format('YYYYMMDD') + 'T' + now.custom_format('HHMMSS') + 'Z'
	date := now.custom_format('YYYYMMDD')
	if body_hash == '' {
		signed_headers['x-amz-content-sha256'] = sha256_hex(payload)
	} else {
		signed_headers['x-amz-content-sha256'] = body_hash
	}
	signed_headers['x-amz-date'] = amz_date

	mut header_names := signed_headers.keys()
	header_names.sort()
	mut canonical_headers := ''
	for name in header_names {
		canonical_headers += '${name}:${signed_headers[name].trim_space()}\n'
	}
	signed_header_names := header_names.join(';')

	canonical_uri := url_encode_path(parsed.path)
	canonical_query := canonical_query_string(parsed.query)
	payload_hash := signed_headers['x-amz-content-sha256']
	canonical_request := '${method}\n${canonical_uri}\n${canonical_query}\n${canonical_headers}\n${signed_header_names}\n${payload_hash}'

	scope := '${date}/${c.region}/s3/aws4_request'
	string_to_sign := 'AWS4-HMAC-SHA256\n${amz_date}\n${scope}\n${sha256_text(canonical_request)}'

	key := c.signing_key(date)
	signature := hmac_sha256(key, string_to_sign).map(hex_byte).join('')

	auth := 'AWS4-HMAC-SHA256 Credential=${c.access_key}/${scope}, SignedHeaders=${signed_header_names}, Signature=${signature}'
	mut out := map[string]string{}
	for k, v in signed_headers {
		out[k] = v
	}
	out['Authorization'] = auth
	return out
}

fn hex_byte(b u8) string {
	return '${b:02x}'
}

pub struct UrlParts {
pub:
	scheme string
	host   string
	path   string
	query  map[string]string
}

pub fn parse_url(url string) UrlParts {
	mut rest := url
	mut scheme := 'http'
	if rest.starts_with('https://') {
		scheme = 'https'
		rest = rest['https://'.len..]
	} else if rest.starts_with('http://') {
		rest = rest['http://'.len..]
	}
	mut host := rest
	mut path := '/'
	mut query := map[string]string{}
	slash := rest.index('/') or { -1 }
	if slash >= 0 {
		host = rest[..slash]
		path = rest[slash..]
	}
	q := path.index('?') or { -1 }
	if q >= 0 {
		query = parse_query_string(path[q + 1..])
		path = path[..q]
	}
	return UrlParts{
		scheme: scheme
		host: host
		path: path
		query: query
	}
}

fn url_encode_path(path string) string {
	mut out := ''
	for seg in path.split('/') {
		out += '/' + url_encode(seg)
	}
	if out == '' {
		out = '/'
	}
	return out
}

fn canonical_query_string(query map[string]string) string {
	mut keys := query.keys()
	keys.sort()
	mut parts := []string{}
	for k in keys {
		parts << url_encode(k) + '=' + url_encode(query[k])
	}
	return parts.join('&')
}

fn (c &S3Client) do_request(method string, url string, headers map[string]string, payload []u8) !http.Response {
	now := now_utc()
	signed := c.sign_request(method, url, headers, payload, '', now)
	mut req := http.new_request(method_from_str(method), url, payload.bytestr())
	for k, v in signed {
		req.add_custom_header(k, v)!
	}
	req.read_timeout = 60 * time.second
	req.write_timeout = 60 * time.second
	resp := req.do()!
	return resp
}

pub fn (c &S3Client) put_object(bucket string, key string, data []u8, content_type string, metadata map[string]string) ! {
	url := c.object_url(bucket, key)
	mut headers := map[string]string{}
	if content_type != '' {
		headers['Content-Type'] = content_type
	}
	for k, v in metadata {
		if v != '' {
			headers['x-amz-meta-' + k.to_lower()] = v
		}
	}
	resp := c.do_request('PUT', url, headers, data)!
	if resp.status_code < 200 || resp.status_code >= 300 {
		return error('S3 put_object failed: HTTP ${resp.status_code} ${resp.body}')
	}
}

pub fn (c &S3Client) get_object(bucket string, key string) ![]u8 {
	url := c.object_url(bucket, key)
	resp := c.do_request('GET', url, map[string]string{}, [])!
	if resp.status_code != 200 {
		return error('S3 get_object failed: HTTP ${resp.status_code} ${resp.body}')
	}
	return resp.body.bytes()
}

pub fn (c &S3Client) head_object(bucket string, key string) ! {
	url := c.object_url(bucket, key)
	resp := c.do_request('HEAD', url, map[string]string{}, [])!
	if resp.status_code == 200 {
		return
	}
	if resp.status_code == 404 {
		return error('NoSuchKey')
	}
	return error('S3 head_object failed: HTTP ${resp.status_code}')
}

pub fn (c &S3Client) delete_object(bucket string, key string) ! {
	url := c.object_url(bucket, key)
	resp := c.do_request('DELETE', url, map[string]string{}, [])!
	if resp.status_code < 200 || resp.status_code >= 300 {
		return error('S3 delete_object failed: HTTP ${resp.status_code}')
	}
}

pub fn (c &S3Client) head_bucket(bucket string) ! {
	url := c.bucket_url(bucket)
	resp := c.do_request('HEAD', url, map[string]string{}, [])!
	if resp.status_code == 200 {
		return
	}
	if resp.status_code == 404 {
		return error('NoSuchBucket')
	}
	return error('S3 head_bucket failed: HTTP ${resp.status_code}')
}

pub fn (c &S3Client) create_bucket(bucket string) ! {
	url := c.bucket_url(bucket)
	resp := c.do_request('PUT', url, map[string]string{}, [])!
	if resp.status_code < 200 || resp.status_code >= 300 {
		return error('S3 create_bucket failed: HTTP ${resp.status_code} ${resp.body}')
	}
}

pub fn (c &S3Client) list_buckets() ![]string {
	url := c.base_url() + '/'
	resp := c.do_request('GET', url, map[string]string{}, [])!
	if resp.status_code != 200 {
		return error('S3 list_buckets failed: HTTP ${resp.status_code}')
	}
	body := resp.body
	mut names := []string{}
	mut start := 0
	for {
		open_idx := body.index_after('<Name>', start) or { break }
		close_idx := body.index_after('</Name>', open_idx + 6) or { break }
		names << body[open_idx + 6..close_idx]
		start = close_idx + 7
	}
	return names
}

pub fn (c &S3Client) presigned_get(bucket string, key string, expiry_seconds int) !string {
	now := now_utc()
	date := now.custom_format('YYYYMMDD')
	amz_date := now.custom_format('YYYYMMDD') + 'T' + now.custom_format('HHMMSS') + 'Z'
	url := c.object_url(bucket, key)
	parsed := parse_url(url)
	mut query := parsed.query.clone()
	query['X-Amz-Algorithm'] = 'AWS4-HMAC-SHA256'
	query['X-Amz-Credential'] = url_encode('${c.access_key}/${date}/${c.region}/s3/aws4_request')
	query['X-Amz-Date'] = amz_date
	query['X-Amz-Expires'] = '${expiry_seconds}'
	query['X-Amz-SignedHeaders'] = 'host'

	canonical_uri := url_encode_path(parsed.path)
	canonical_query := canonical_query_string(query)
	canonical_headers := 'host:${parsed.host}\n'
	canonical_request := 'GET\n${canonical_uri}\n${canonical_query}\n${canonical_headers}\nhost\nUNSIGNED-PAYLOAD'

	scope := '${date}/${c.region}/s3/aws4_request'
	string_to_sign := 'AWS4-HMAC-SHA256\n${amz_date}\n${scope}\n${sha256_text(canonical_request)}'
	key_bytes := c.signing_key(date)
	signature := hmac_sha256(key_bytes, string_to_sign).map(hex_byte).join('')

	query['X-Amz-Signature'] = signature
	return '${parsed.scheme}://${parsed.host}${canonical_uri}?${canonical_query_string(query)}'
}

pub fn (c &S3Client) presigned_post(bucket string, key string, content_type string, expiry_seconds int, max_size_bytes int) !map[string]json2.Any {
	now := now_utc()
	date := now.custom_format('YYYYMMDD')
	amz_date := now.custom_format('YYYYMMDD') + 'T' + now.custom_format('HHMMSS') + 'Z'
	expiry_time := now.add(time.Duration(expiry_seconds) * time.second)
	mut expiration := expiry_time.custom_format('YYYY-MM-DD') + 'T'
	expiration += expiry_time.custom_format('HHMMSS') + 'Z'

	mut conditions := []json2.Any{}
	mut bucket_cond := map[string]json2.Any{}
	bucket_cond['bucket'] = json2.Any(bucket)
	conditions << json2.Any(bucket_cond)
	mut key_cond := map[string]json2.Any{}
	key_cond['key'] = json2.Any(key)
	conditions << json2.Any(key_cond)
	mut ct_cond := map[string]json2.Any{}
	ct_cond['Content-Type'] = json2.Any(content_type)
	conditions << json2.Any(ct_cond)
	mut range_cond := []json2.Any{}
	range_cond << json2.Any('content-length-range')
	range_cond << json2.Any(1)
	range_cond << json2.Any(max_size_bytes)
	conditions << json2.Any(range_cond)

	mut policy_obj := map[string]json2.Any{}
	policy_obj['expiration'] = json2.Any(expiration)
	policy_obj['conditions'] = json2.Any(conditions)
	policy_json := encode(policy_obj)
	policy_b64 := base64.encode(policy_json.bytes())

	scope := '${date}/${c.region}/s3/aws4_request'
	string_to_sign := 'AWS4-HMAC-SHA256\n${amz_date}\n${scope}\n${sha256_text(policy_b64)}'
	key_bytes := c.signing_key(date)
	signature := hmac_sha256(key_bytes, string_to_sign).map(hex_byte).join('')

	mut fields := map[string]json2.Any{}
	fields['key'] = json2.Any(key)
	fields['Policy'] = json2.Any(policy_b64)
	fields['X-Amz-Algorithm'] = json2.Any('AWS4-HMAC-SHA256')
	fields['X-Amz-Credential'] = json2.Any('${c.access_key}/${scope}')
	fields['X-Amz-Date'] = json2.Any(amz_date)
	fields['X-Amz-Signature'] = json2.Any(signature)
	fields['Content-Type'] = json2.Any(content_type)

	mut out := map[string]json2.Any{}
	out['url'] = json2.Any(c.bucket_url(bucket))
	out['fields'] = json2.Any(fields)
	return out
}

pub fn (c &S3Client) object_exists(bucket string, key string) bool {
	c.head_object(bucket, key) or { return false }
	return true
}
