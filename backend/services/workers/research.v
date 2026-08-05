module workers

import vsupport
import core
import schemas
import json2
import net.http

const research_system_prompt = "You are a rigorous research assistant.\n\nYour task is to synthesise information from the provided web sources into an accurate,\nwell-structured summary. Follow these rules:\n\n1. Every factual claim must be supported by at least one provided source.\n2. Do not invent facts not present in the sources.\n3. When sources conflict, report both perspectives and note the discrepancy.\n4. Label derived values, assumptions, and confidence levels explicitly.\n5. For each key claim, include the source URL in [brackets].\n\nReturn a JSON object with exactly this structure:\n{\n  \"summary\": \"...\",\n  \"key_findings\": [\"...\", \"...\"],\n  \"discrepancies\": [\"...\"],\n  \"confidence\": 0.0,\n  \"limitations\": [\"...\"]\n}\n\nThe confidence value must be a finite number between 0.0 and 1.0."

const research_search_url = 'https://html.duckduckgo.com/html/'

const user_agent = 'AgentOS-Research/1.0'

const max_query_count = 3

const max_source_count = 20

const max_search_response_bytes = 2000000

const max_page_response_bytes = 5000000

const max_extracted_text_length = 8000

const max_synthesis_text_length = 3000

const max_redirects = 5

const allowed_schemes = ['http', 'https']

const allowed_content_types = ['application/xhtml+xml', 'text/html', 'text/plain']

const network_policy_enabled = true

pub fn research_worker_run(mut w BaseWorker, worker_input schemas.WorkerInput) !schemas.WorkerResult {
	mut query := normalise_query(vsupport.jstr(worker_input.inputs, 'query'))
	mut q := query
	if q == '' {
		q = worker_input.objective
	}
	query = normalise_query(q)
	max_sources := parse_max_sources(vsupport.jint(worker_input.inputs, 'max_sources'))
	require_cross_verification := vsupport.jbool(worker_input.inputs, 'require_cross_verification')

	queries_content, query_tokens := w.llm_call(
		'You are a search-query generator. Given a research objective, produce three diverse and specific web search queries. Return only a JSON object with this structure: {"queries": ["...", "...", "..."]}.',
		'Research objective: ${query}',
		{'type': json2.Any('json_object')}, 0.3, none)!

	queries := parse_queries(queries_content, query)

	mut sources := []map[string]json2.Any{}
	mut seen_hashes := map[string]bool{}
	mut seen_urls := map[string]bool{}

	for search_query in queries {
		if sources.len >= max_sources {
			break
		}
		remaining := max_sources - sources.len
		mut retrieved := search_and_fetch(mut w, search_query, remaining) or { []map[string]json2.Any{} }
		for mut source in retrieved {
			source_url := canonicalise_url(safe_string(source['url'] or { json2.Any('') }))
			extracted_text := normalise_text(safe_string(source['extracted_text'] or { json2.Any('') }))
			if source_url == '' || extracted_text == '' {
				continue
			}
			if source_url in seen_urls {
				continue
			}
			content_hash := vsupport.sha256_text(extracted_text)
			if content_hash in seen_hashes {
				continue
			}
			seen_urls[source_url] = true
			seen_hashes[content_hash] = true
			source['url'] = json2.Any(source_url)
			source['extracted_text'] = json2.Any(extracted_text)
			source['content_hash'] = json2.Any(content_hash)
			sources << source
			if sources.len >= max_sources {
				break
			}
		}
	}

	if sources.len == 0 {
		return schemas.WorkerResult{
			subtask_id: worker_input.subtask_id
			status: 'failed'
			summary: 'No web sources could be retrieved for the given query.'
			error_code: 'NO_SOURCES_FOUND'
			error_message: "Query: '${query}'"
			confidence_estimate: 0.0
			resource_usage: schemas.ResourceUsage{tokens_total: normalise_token_count(query_tokens)}
		}
	}

	mut source_dicts := []json2.Any{}
	for source in sources {
		mut s := vsupport.jmap()
		s['url'] = json2.Any(safe_string(source['url'] or { json2.Any('') }))
		s['title'] = json2.Any(safe_string(source['title'] or { json2.Any('') }))
		mut text := safe_string(source['extracted_text'] or { json2.Any('') })
		if text.len > max_synthesis_text_length {
			text = text[..max_synthesis_text_length]
		}
		s['text'] = json2.Any(text)
		source_dicts << json2.Any(s)
	}
	sources_text := vsupport.encode_pretty_arr(source_dicts)

	synthesis_content, synthesis_tokens := w.llm_call(research_system_prompt,
		'Research objective: ${query}\n\nRetrieved sources:\n${sources_text}',
		{'type': json2.Any('json_object')}, 0.2, none)!

	mut synthesis := parse_synthesis(synthesis_content)
	mut total_confidence := clamp_confidence(vsupport.jf64(synthesis, 'confidence'), 0.5)

	mut unique_publishers := map[string]bool{}
	for source in sources {
		publisher := safe_string(source['publisher'] or { json2.Any('') }).to_lower()
		if publisher != '' {
			unique_publishers[publisher] = true
		}
	}
	if require_cross_verification && unique_publishers.len < 2 {
		total_confidence = clamp_confidence(total_confidence * 0.7, 0.0)
		limitation := 'Cross-verification was required, but fewer than two independent publishers were retrieved.'
		mut limitations := vsupport.jarr(synthesis, 'limitations').clone()
		mut found := false
		for l in limitations {
			match l {
				string {
					if l == limitation {
						found = true
					}
				}
				else {}
			}
		}
		if !found {
			limitations << json2.Any(limitation)
		}
		synthesis['limitations'] = json2.Any(limitations)
	}

	mut output_payload := vsupport.jmap()
	output_payload['sources'] = json2.Any(source_dicts)
	output_payload['synthesis'] = json2.Any(synthesis)
	mut queries_any := []json2.Any{}
	for qq in queries {
		queries_any << json2.Any(qq)
	}
	output_payload['queries_used'] = json2.Any(queries_any)
	output_payload['source_count'] = json2.Any(sources.len)
	output_json := vsupport.encode_pretty(output_payload)
	output_key := core.artifact_key(worker_input.task_id.str(), 'research_${worker_input.subtask_id}.json')
	core.upload_text(core.settings().minio_artifacts_bucket, output_key, output_json, 'application/json', {})!

	w.record_tool_call('upload_artifact', 'key=${output_key}', 'size=${output_json.len} bytes', none, true, none, none, none)

	mut evidence_references := []schemas.EvidenceReference{}
	for source in sources {
		evidence_references << schemas.EvidenceReference{
			source_url: safe_string(source['url'] or { json2.Any('') })
			excerpt: truncate_safe(safe_string(source['extracted_text'] or { json2.Any('') }), 300)
			retrieval_timestamp: vsupport.now_utc()
			content_hash: safe_string(source['content_hash'] or { json2.Any('') })
			confidence: clamp_confidence(vsupport.jf64(source, 'confidence'), 0.7)
			publisher_name: safe_string(source['publisher'] or { json2.Any('') })
		}
	}

	mut summary := safe_string(synthesis['summary'] or { json2.Any('') })
	if summary.len > 500 {
		summary = summary[..500]
	}
	return schemas.WorkerResult{
		subtask_id: worker_input.subtask_id
		status: 'completed'
		summary: summary
		output_keys: [output_key]
		output_data: {
			'summary':       vsupport.jget(synthesis, 'summary')
			'key_findings':  vsupport.jget(synthesis, 'key_findings')
			'discrepancies': vsupport.jget(synthesis, 'discrepancies')
			'limitations':   vsupport.jget(synthesis, 'limitations')
			'source_count':  json2.Any(sources.len)
		}
		evidence_references: evidence_references
		validation_notes: [
			'Sources retrieved: ${sources.len}'
			'Independent publishers: ${unique_publishers.len}'
			'Queries used: ${vsupport.encode_arr(queries_any)}'
			'Cross-verification required: ${require_cross_verification}'
		]
		confidence_estimate: total_confidence
		resource_usage: schemas.ResourceUsage{tokens_total: normalise_token_count(query_tokens) + normalise_token_count(synthesis_tokens)}
	}
}

struct FetchedPage {
mut:
	url       string
	title     string
	text      string
	publisher string
}

fn search_and_fetch(mut w BaseWorker, query string, max_results int) ![]map[string]json2.Any {
	if max_results <= 0 {
		return []map[string]json2.Any{}
	}
	client := vsupport.new_http_json_client('', {}, 30)
	_ = client
	search_start := vsupport.monotonic_ms()
	mut headers := map[string]string{}
	headers['User-Agent'] = user_agent
	headers['Accept-Language'] = 'en-US,en;q=0.9'
	search_url := research_search_url + '?q=' + vsupport.url_encode(query)
	resp := vsupport.http_get_bytes(search_url, headers, 15) or {
		w.record_tool_call('web_search', "query='${query}'", 'request failed', int(vsupport.monotonic_ms() - search_start), false, err.msg(), none, none)
		return []map[string]json2.Any{}
	}
	status_code := resp.status_code
	body := resp.body
	elapsed_ms := int(vsupport.monotonic_ms() - search_start)
	w.record_tool_call('web_search', "query='${query}'", 'status=${status_code}, bytes=${body.len}, url=${search_url[..vsupport.min_int(search_url.len, 120)]}', elapsed_ms, status_code == 200, none, none, none)
	if status_code != 200 {
		return []map[string]json2.Any{}
	}
	search_html := body
	doc := vsupport.html_parse(search_html)
	result_links := doc.select('a.result__a')
	mut urls := []string{}
	mut seen := map[string]bool{}
	for link in result_links {
		href := link.get_attr('href')
		resolved_url := resolve_search_result_url(href, search_url)
		if resolved_url == '' {
			continue
		}
		canonical_url := canonicalise_url(resolved_url)
		if canonical_url == '' || canonical_url in seen {
			continue
		}
		seen[canonical_url] = true
		urls << canonical_url
		if urls.len >= max_results {
			break
		}
	}

	mut sources := []map[string]json2.Any{}
	for url in urls {
		page_start := vsupport.monotonic_ms()
		fetched := fetch_page(mut w, url) or {
			w.record_tool_call('fetch_url', 'url=${url[..vsupport.min_int(url.len, 120)]}', 'request failed', int(vsupport.monotonic_ms() - page_start), false, err.msg(), none, none)
			continue
		}
		if fetched.text.len < 50 {
			w.record_tool_call('fetch_url', 'url=${url[..vsupport.min_int(url.len, 120)]}', 'insufficient_text_chars=${fetched.text.len}', int(vsupport.monotonic_ms() - page_start), false, 'insufficient text', none, none)
			continue
		}
		w.record_tool_call('fetch_url', 'url=${url[..vsupport.min_int(url.len, 120)]}', 'status=200, chars=${fetched.text.len}, final_url=${fetched.url[..vsupport.min_int(fetched.url.len, 120)]}', int(vsupport.monotonic_ms() - page_start), true, none, none, none)
		mut source := vsupport.jmap()
		source['url'] = json2.Any(fetched.url)
		source['title'] = json2.Any(fetched.title)
		source['extracted_text'] = json2.Any(fetched.text)
		source['retrieval_timestamp'] = json2.Any(vsupport.iso_now())
		source['confidence'] = json2.Any(0.75)
		source['publisher'] = json2.Any(fetched.publisher)
		sources << source
	}
	return sources
}

fn fetch_page(mut w BaseWorker, url string) !FetchedPage {
	if network_policy_enabled {
		validate_public_url(url)!
	}
	mut headers := map[string]string{}
	headers['User-Agent'] = user_agent
	headers['Accept'] = 'text/html,application/xhtml+xml,text/plain;q=0.9'
	headers['Accept-Language'] = 'en-US,en;q=0.9'
	// manual redirect following with policy re-validation
	mut current := url
	for redirect_count in 0 .. max_redirects + 1 {
		resp := vsupport.http_get_bytes(current, headers, 20) or { return err }
		if resp.status_code in [301, 302, 303, 307, 308] {
			location := resp.header.get_custom('location', http.HeaderQueryConfig{}) or { return error('redirect without location') }
			if redirect_count >= max_redirects {
				return error('Maximum redirect count exceeded')
			}
			current = resolve_redirect(current, location)
			continue
		}
		if resp.status_code != 200 {
			return error('HTTP ${resp.status_code}')
		}
		content_type := (resp.header.get_custom('content-type', http.HeaderQueryConfig{}) or { '' }).split(';')[0].trim_space().to_lower()
		if content_type !in allowed_content_types {
			return error('unsupported content type: ${content_type}')
		}
		page_text := resp.body
		mut title := ''
		mut body_text := ''
		if content_type == 'text/plain' {
			body_text = normalise_text(page_text)
		} else {
			doc := vsupport.html_parse(page_text)
			doc.remove_all(['script', 'style', 'noscript', 'template', 'svg', 'canvas', 'nav', 'header', 'footer', 'aside', 'form'])
			title = vsupport.html_title(doc)
			body_text = normalise_text(doc.get_text(' ', true))
		}
		if body_text.len > max_extracted_text_length {
			body_text = body_text[..max_extracted_text_length]
		}
		publisher := publisher_from_url(current)
		return FetchedPage{
			url: current
			title: title
			text: body_text
			publisher: publisher
		}
	}
	return error('Maximum redirect count exceeded')
}

fn validate_public_url(url string) ! {
	parsed := vsupport.parse_url(url)
	scheme := parsed.scheme.to_lower()
	if scheme !in allowed_schemes {
		return error('Unsupported URL scheme')
	}
	if parsed.host == '' {
		return error('URL hostname is missing')
	}
	hostname := parsed.host.trim_right('.').to_lower()
	if hostname == 'localhost' || hostname == 'localhost.localdomain' {
		return error('Localhost URLs are not permitted')
	}
	// resolve and reject non-public addresses
	resolved := resolve_host(hostname) or { return error('URL hostname could not be resolved') }
	for addr in resolved {
		if !addr.starts_with('127.') && !addr.starts_with('10.') && !addr.starts_with('192.168.') && !addr.starts_with('172.') && addr != '::1' {
			continue
		}
		return error('Hostname resolved to a non-public IP address')
	}
}

fn resolve_host(hostname string) ![]string {
	addrs := net_lookup_host(hostname) or { return error('resolve failed') }
	return addrs
}

fn net_lookup_host(hostname string) ![]string {
	return vsupport.dns_lookup(hostname)
}

fn resolve_redirect(base string, location string) string {
	if location.starts_with('http://') || location.starts_with('https://') {
		return location
	}
	parsed := vsupport.parse_url(base)
	if location.starts_with('/') {
		return '${parsed.scheme}://${parsed.host}${location}'
	}
	base_path := parsed.path
	slash := base_path.last_index('/') or { -1 }
	dir := if slash >= 0 { base_path[..slash + 1] } else { '/' }
	return '${parsed.scheme}://${parsed.host}${dir}${location}'
}

fn parse_queries(content string, fallback_query string) []string {
	parsed := vsupport.decode_json_any(content) or { json2.Any(json2.Null{}) }
	mut raw_queries := []json2.Any{}
	match parsed {
		map[string]json2.Any {
			raw_queries = vsupport.jarr(parsed, 'queries')
		}
		[]json2.Any {
			raw_queries = parsed.clone()
		}
		else {}
	}
	mut queries := []string{}
	mut seen := map[string]bool{}
	for item in raw_queries {
		match item {
			string {
				q := normalise_query(item)
				if q == '' {
					continue
				}
				key := q.to_lower()
				if key in seen {
					continue
				}
				seen[key] = true
				queries << q
				if queries.len >= max_query_count {
					break
				}
			}
			else {}
		}
	}
	if queries.len == 0 {
		return [fallback_query]
	}
	return queries
}

fn parse_synthesis(content string) map[string]json2.Any {
	parsed := vsupport.decode_json(content) or { map[string]json2.Any{} }
	mut summary := normalise_text(content)
	mut key_findings := []string{}
	mut discrepancies := []string{}
	mut limitations := []string{}
	mut confidence := 0.5
	if parsed.len == 0 {
		limitations << 'The synthesis response was not valid JSON; the raw response was retained.'
	} else {
		summary = normalise_text(vsupport.jstr(parsed, 'summary'))
		key_findings = normalise_string_list(parsed, 'key_findings')
		discrepancies = normalise_string_list(parsed, 'discrepancies')
		limitations = normalise_string_list(parsed, 'limitations')
		confidence = clamp_confidence(vsupport.jf64(parsed, 'confidence'), 0.5)
		if summary == '' {
			summary = 'No summary was returned by the synthesis model.'
			limitations << 'The synthesis model returned an empty summary.'
		}
	}
	mut result := vsupport.jmap()
	result['summary'] = json2.Any(summary)
	result['key_findings'] = json2.Any(vsupport.strings_to_any(key_findings))
	result['discrepancies'] = json2.Any(vsupport.strings_to_any(discrepancies))
	result['confidence'] = json2.Any(confidence)
	result['limitations'] = json2.Any(vsupport.strings_to_any(limitations))
	return result
}

fn normalise_string_list(m map[string]json2.Any, key string) []string {
	arr := vsupport.jarr(m, key)
	mut out := []string{}
	for v in arr {
		match v {
			string {
				text := normalise_text(v)
				if text != '' {
					out << text
				}
			}
			else {}
		}
	}
	return out
}

fn resolve_search_result_url(href string, base_url string) string {
	if href == '' {
		return ''
	}
	resolved := resolve_redirect(base_url, href)
	parsed := vsupport.parse_url(resolved)
	hostname := parsed.host.to_lower()
	if hostname.ends_with('duckduckgo.com') {
		// extract uddg target parameter
		q := parsed.query.clone()
		if target := q['uddg'] {
			target_parsed := vsupport.parse_url(vsupport.url_decode(target))
			if target_parsed.scheme in allowed_schemes {
				return vsupport.url_decode(target)
			}
		}
	}
	if parsed.scheme in allowed_schemes {
		return resolved
	}
	return ''
}

fn canonicalise_url(url string) string {
	if url == '' {
		return ''
	}
	parsed := vsupport.parse_url(url)
	scheme := parsed.scheme.to_lower()
	hostname := parsed.host.to_lower().trim_right('.')
	if scheme !in allowed_schemes || hostname == '' {
		return ''
	}
	mut path := parsed.path
	if path == '' {
		path = '/'
	}
	mut result := '${scheme}://${hostname}${path}'
	if parsed.query.len > 0 {
		mut parts := []string{}
		mut keys := parsed.query.keys()
		keys.sort()
		for k in keys {
			parts << vsupport.url_encode(k) + '=' + vsupport.url_encode(parsed.query[k])
		}
		result += '?' + parts.join('&')
	}
	return result
}

fn decode_body(body []u8) string {
	return body.bytestr()
}

fn publisher_from_url(url string) string {
	parsed := vsupport.parse_url(url)
	mut hostname := parsed.host.to_lower().trim_right('.')
	if hostname.starts_with('www.') {
		hostname = hostname[4..]
	}
	return hostname
}

fn normalise_text(value string) string {
	return value.fields().join(' ')
}

fn normalise_query(value string) string {
	q := normalise_text(value)
	if q.len > 500 {
		return q[..500]
	}
	return q
}

fn parse_max_sources(value int) int {
	mut parsed := value
	if parsed <= 0 {
		parsed = 5
	}
	if parsed > max_source_count {
		parsed = max_source_count
	}
	return parsed
}

fn clamp_confidence(value f64, default f64) f64 {
	mut confidence := value
	if confidence == 0.0 && value == 0.0 {
		// preserve explicit 0.0 from json (jf64 returns 0 for missing too)
		confidence = value
	}
	if !vsupport.is_finite(confidence) {
		confidence = default
	}
	if confidence < 0.0 {
		confidence = 0.0
	}
	if confidence > 1.0 {
		confidence = 1.0
	}
	return confidence
}

fn normalise_token_count(value int) int {
	if value < 0 {
		return 0
	}
	return value
}

fn safe_string(v json2.Any) string {
	match v {
		string { return v }
		else { return '' }
	}
}

fn truncate_safe(s string, n int) string {
	if s.len <= n {
		return s
	}
	return s[..n]
}
