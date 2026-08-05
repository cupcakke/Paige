module vsupport

import compress.zlib
import json2

// Minimal PDF text extractor: parses the object structure, decompresses
// FlateDecode content streams and extracts text-showing operators (Tj/TJ).

pub struct PdfResult {
pub:
	text        string
	page_count  int
	metadata    map[string]string
	is_encrypted bool
}

pub fn pdf_extract(data []u8) !PdfResult {
	if data.len < 5 || data[..5].bytestr() != '%PDF-' {
		return error('not a pdf document')
	}
	content := data.bytestr()
	mut objects := parse_pdf_objects(content)

	// root catalog
	mut root_ref := ''
	mut info_ref := ''
	mut is_encrypted := false
	for obj in objects {
		if obj.dict.contains('/Type') && obj.dict.contains('/Pages') {
			if v := pdf_dict_get(obj.dict, '/Root') {
				root_ref = v
			}
			if v := pdf_dict_get(obj.dict, '/Info') {
				info_ref = v
			}
			if obj.dict.contains('/Encrypt') {
				is_encrypted = true
			}
		}
	}

	mut page_refs := []string{}
	if root_ref != '' {
		if root_obj := find_object(objects, root_ref) {
			pages_ref := pdf_dict_get(root_obj.dict, '/Pages') or { '' }
			collect_page_refs(objects, pages_ref, mut page_refs)
		}
	}

	mut page_texts := []string{}
	for page_ref in page_refs {
		page_obj := find_object(objects, page_ref) or { continue }
		content_ref := pdf_dict_get(page_obj.dict, '/Contents') or { '' }
		mut stream_data := []u8{}
		if content_ref != '' {
			if content_ref.starts_with('[') {
				for item in content_ref.trim('[').trim(']').split(' ') {
					mut ref := item.trim_space()
					if ref == '' {
						continue
					}
					if obj := find_object(objects, ref) {
						if obj.stream.len > 0 {
							stream_data << obj.stream
						}
					}
				}
			} else {
				if obj := find_object(objects, content_ref) {
					if obj.stream.len > 0 {
						stream_data = obj.stream.clone()
					}
				}
			}
		}
		page_texts << pdf_stream_to_text(stream_data)
	}

	mut metadata := map[string]string{}
	if info_ref != '' {
		if info_obj := find_object(objects, info_ref) {
			for key in ['Title', 'Author', 'Subject', 'Keywords', 'Creator', 'Producer', 'CreationDate', 'ModDate'] {
				if v := pdf_dict_get(info_obj.dict, '/' + key) {
					metadata[key] = pdf_string_unescape(v)
				}
			}
		}
	}

	return PdfResult{
		text: page_texts.join('\n')
		page_count: page_texts.len
		metadata: metadata
		is_encrypted: is_encrypted
	}
}

struct PdfObject {
mut:
	num     int
	gen     int
	dict    string
	stream  []u8
}

fn parse_pdf_objects(content string) []PdfObject {
	mut objects := []PdfObject{}
	mut pos := 0
	for {
		obj_idx := content.index_after(' obj', pos) or { break }
		// find the object number before ' obj'
		start := last_index_before(content, '\n', obj_idx)
		header := content[start..obj_idx].trim_space()
		parts := header.fields()
		if parts.len < 2 {
			pos = obj_idx + 4
			continue
		}
		num := parse_int(parts[0]) or { 0 }
		gen := parse_int(parts[1]) or { 0 }
		body_start := obj_idx + 4
		endobj_idx := content.index_after('\nendobj', body_start) or { content.index_after('endobj', body_start) or { break } }
		body := content[body_start..endobj_idx]
		mut dict := ''
		mut stream_data := []u8{}
		stream_idx := body.index('stream') or { -1 }
		if stream_idx >= 0 {
			dict = body[..stream_idx]
			mut stream_start := stream_idx + 6
			if stream_start < body.len && body[stream_start] == `\r` {
				stream_start++
			}
			if stream_start < body.len && body[stream_start] == `\n` {
				stream_start++
			}
			mut stream_end := body.len
			es_idx := body.index_after('endstream', stream_start) or { -1 }
			if es_idx >= 0 {
				stream_end = es_idx
			}
			stream_data = body[stream_start..stream_end].bytes()
		} else {
			dict = body
		}
		objects << PdfObject{
			num: num
			gen: gen
			dict: dict
			stream: stream_data
		}
		pos = endobj_idx + 7
	}
	return objects
}

fn find_object(objects []PdfObject, ref string) ?&PdfObject {
	parts := ref.trim_space().fields()
	if parts.len < 1 {
		return none
	}
	num := parse_int(parts[0]) or { return none }
	for i in 0 .. objects.len {
		if objects[i].num == num {
			return &objects[i]
		}
	}
	return none
}

fn pdf_dict_get(dict string, key string) ?string {
	idx := dict.index(key) or { return none }
	rest := dict[idx + key.len..].trim_space_left()
	if rest.starts_with('/') {
		// indirect reference: "12 0 R"
		fields := rest.fields()
		if fields.len >= 3 && fields[2] == 'R' {
			return '${fields[0]} ${fields[1]} R'
		}
	}
	if rest.starts_with('[') {
		end := rest.index(']') or { return none }
		return rest[..end + 1]
	}
	if rest.starts_with('(') {
		end := rest.index(')') or { return none }
		return rest[..end + 1]
	}
	if rest.starts_with('<') {
		end := rest.index('>') or { return none }
		return rest[..end + 1]
	}
	// bare token (number/name)
	mut end := 0
	for end < rest.len {
		c := rest[end]
		if c == ` ` || c == `\n` || c == `\r` || c == `\t` || c == `/` || c == `>` {
			break
		}
		end++
	}
	if end == 0 {
		return none
	}
	return rest[..end]
}

fn collect_page_refs(objects []PdfObject, pages_ref string, mut out []string) {
	if pages_ref == '' {
		return
	}
	pages_obj := find_object(objects, pages_ref) or { return }
	kids := pdf_dict_get(pages_obj.dict, '/Kids') or { return }
	inner := kids.trim('[').trim(']')
	for part in inner.split('R') {
		ref := part.trim_space()
		if ref == '' {
			continue
		}
		fields := ref.fields()
		if fields.len < 2 {
			continue
		}
		kid := '${fields[0]} ${fields[1]} R'
		kid_obj := find_object(objects, kid) or { continue }
		if kid_obj.dict.contains('/Kids') {
			collect_page_refs(objects, kid, mut out)
		} else if kid_obj.dict.contains('/Contents') || kid_obj.dict.contains('/Type') {
			out << kid
		}
	}
}

fn pdf_stream_to_text(stream []u8) string {
	mut data := stream.clone()
	if stream.len > 2 && stream[0] == 0x78 && stream[1] == 0x9c {
		data = zlib.decompress(stream) or { stream }
	}
	content := data.bytestr()
	// extract text between BT and ET blocks
	mut text_parts := []string{}
	mut pos := 0
	for {
		bt := content.index_after('BT', pos) or { break }
		et := content.index_after('ET', bt + 2) or { break }
		block := content[bt + 2..et]
		text_parts << extract_text_ops(block)
		pos = et + 2
	}
	return text_parts.join(' ')
}

fn extract_text_ops(block string) string {
	mut out := ''
	mut i := 0
	for i < block.len {
		c := block[i]
		if c == `(` {
			// literal string
			mut depth := 1
			mut j := i + 1
			mut s := ''
			for j < block.len && depth > 0 {
				if block[j] == `\\` && j + 1 < block.len {
					s += pdf_escape_char(block[j + 1])
					j += 2
					continue
				}
				if block[j] == `(` {
					depth++
				} else if block[j] == `)` {
					depth--
					if depth == 0 {
						break
					}
				}
				s += block[j].ascii_str()
				j++
			}
			out += s
			i = j + 1
			continue
		}
		if c == `<` && i + 1 < block.len && block[i + 1] != `<` {
			// hex string
			j := block.index_after('>', i) or { block.len }
			hex_str := block[i + 1..j]
			mut s := ''
			mut k := 0
			for k + 1 < hex_str.len {
				byte_val := (hex_digit(hex_str[k]) or { 0 }) << 4 | (hex_digit(hex_str[k + 1]) or { 0 })
				if byte_val >= 32 && byte_val < 127 {
					s += byte_val.ascii_str()
				}
				k += 2
			}
			out += s
			i = j + 1
			continue
		}
		i++
	}
	return out
}

fn pdf_escape_char(c u8) string {
	return match c {
		`n` { '\n' }
		`r` { '\r' }
		`t` { '\t' }
		`b` { '\b' }
		`f` { '\f' }
		`(` { '(' }
		`)` { ')' }
		`\\` { '\\' }
		else { c.ascii_str() }
	}
}

fn pdf_string_unescape(s string) string {
	trimmed := s.trim_space()
	if trimmed.starts_with('(') && trimmed.ends_with(')') {
		return trimmed[1..trimmed.len - 1]
	}
	if trimmed.starts_with('<') && trimmed.ends_with('>') {
		hex_str := trimmed[1..trimmed.len - 1]
		mut out := ''
		mut k := 0
		for k + 1 < hex_str.len {
			byte_val := (hex_digit(hex_str[k]) or { 0 }) << 4 | (hex_digit(hex_str[k + 1]) or { 0 })
			if byte_val >= 32 && byte_val < 127 {
				out += byte_val.ascii_str()
			}
			k += 2
		}
		return out
	}
	return trimmed
}

pub fn pdf_metadata_to_json(m map[string]string) map[string]json2.Any {
	mut out := map[string]json2.Any{}
	for k, v in m {
		out[k] = json2.Any(v)
	}
	return out
}
