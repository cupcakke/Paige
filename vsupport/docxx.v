module vsupport

import json2

pub struct DocxContent {
pub:
	paragraphs []string
	tables     [][]string
	metadata   map[string]json2.Any
}

pub fn docx_parse(data []u8) !DocxContent {
	entries := zip_read_all(data)!
	document_xml := entries['word/document.xml'] or { return error('word/document.xml not found in docx') }
	text := document_xml.bytestr()

	mut paragraphs := []string{}
	mut tables := [][]string{}

	mut pos := 0
	for {
		p_open := text.index_after('<w:p>', pos) or { text.index_after('<w:p ', pos) or { break } }
		p_close := text.index_after('</w:p>', p_open) or { break }
		para_xml := text[p_open..p_close]
		para_text := extract_w_text(para_xml)
		if para_text.trim_space() != '' {
			paragraphs << para_text
		}
		pos = p_close + 6
	}

	mut tpos := 0
	for {
		t_open := text.index_after('<w:tbl>', tpos) or { break }
		t_close := text.index_after('</w:tbl>', t_open) or { break }
		tbl_xml := text[t_open..t_close]
		mut rows := [][]string{}
		mut rpos := 0
		for {
			r_open := tbl_xml.index_after('<w:tr>', rpos) or { tbl_xml.index_after('<w:tr ', rpos) or { break } }
			r_close := tbl_xml.index_after('</w:tr>', r_open) or { break }
			row_xml := tbl_xml[r_open..r_close]
			mut cells := []string{}
			mut cpos := 0
			for {
				c_open := row_xml.index_after('<w:tc>', cpos) or { row_xml.index_after('<w:tc ', cpos) or { break } }
				c_close := row_xml.index_after('</w:tc>', c_open) or { break }
				cell_xml := row_xml[c_open..c_close]
				cells << extract_w_text(cell_xml)
				cpos = c_close + 7
			}
			rows << cells
			rpos = r_close + 7
		}
		tables << rows
		tpos = t_close + 8
	}

	core_props := parse_core_properties(entries)
	return DocxContent{
		paragraphs: paragraphs
		tables: tables
		metadata: core_props
	}
}

fn extract_w_text(xml string) string {
	mut out := ''
	mut pos := 0
	for {
		t_open := xml.index_after('<w:t', pos) or { break }
		gt := xml.index_after('>', t_open) or { break }
		t_close := xml.index_after('</w:t>', gt + 1) or { break }
		out += xml[gt + 1..t_close]
		pos = t_close + 6
	}
	return html_entity_decode(out)
}

fn parse_core_properties(entries map[string][]u8) map[string]json2.Any {
	mut out := map[string]json2.Any{}
	names := ['docProps/core.xml', 'docProps/app.xml']
	for name in names {
		if xml_data := entries[name] {
			text := xml_data.bytestr()
			for prop in ['title', 'creator', 'subject', 'keywords', 'category', 'description', 'lastModifiedBy', 'revision', 'created', 'modified'] {
				open_tag := '<${prop}>'
				closing_tag := '</${prop}>'
				o := text.index(open_tag) or { continue }
				c := text.index_after(closing_tag, o) or { continue }
				out[prop] = json2.Any(html_entity_decode(text[o + open_tag.len..c]))
			}
		}
	}
	return out
}
