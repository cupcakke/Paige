module vsupport

import encoding.csv
import json2
import strings

pub struct TableData {
pub:
	columns []string
	rows    [][]string
}

pub fn csv_parse(data string, has_header bool) !TableData {
	config := csv.ReaderConfig{
		delimiter: `,`
	}
	mut reader := csv.new_reader(data, config)
	mut rows := [][]string{}
	for {
		row := reader.read() or { break }
		rows << row
	}
	if rows.len == 0 {
		return error('CSV contains no rows')
	}
	mut columns := []string{}
	mut body := rows.clone()
	if has_header {
		columns = rows[0].clone()
		body = rows[1..].clone()
	} else {
		for i in 0 .. rows[0].len {
			columns << 'column_${i + 1}'
		}
	}
	return TableData{
		columns: columns
		rows: body
	}
}

pub fn csv_to_text(table TableData) string {
	mut lines := []string{}
	lines << table.columns.join(',')
	for row in table.rows {
		lines << row.join(',')
	}
	return lines.join('\n')
}

pub fn table_preview(table TableData, limit int) []json2.Any {
	mut out := []json2.Any{}
	count := if limit < table.rows.len { limit } else { table.rows.len }
	for i in 0 .. count {
		mut rec := map[string]json2.Any{}
		for c, col in table.columns {
			val := if c < table.rows[i].len { table.rows[i][c] } else { '' }
			rec[col] = json2.Any(val)
		}
		out << json2.Any(rec)
	}
	return out
}

pub struct ColumnStat {
pub:
	name         string
	null_count   int
	null_percent f64
	unique_count int
	is_unique    bool
	is_numeric   bool
	is_datetime  bool
	min          string
	max          string
	mean         f64
	has_min      bool
	has_max      bool
	has_mean     bool
	sample_values []string
}

pub fn infer_schema(table TableData) (map[string]json2.Any, []string) {
	mut schema := map[string]json2.Any{}
	mut issues := []string{}
	row_count := table.rows.len
	if row_count == 0 {
		issues << 'The dataset contains no rows.'
	}
	if table.columns.len == 0 {
		issues << 'The dataset contains no columns.'
	}
	for col_idx, column in table.columns {
		mut values := []string{}
		mut null_count := 0
		for row in table.rows {
			if col_idx < row.len {
				val := row[col_idx].trim_space()
				if val == '' {
					null_count++
				} else {
					values << val
				}
			} else {
				null_count++
			}
		}
		mut null_percent := if row_count > 0 { f64(null_count) / f64(row_count) * 100.0 } else { 0.0 }
		null_percent = round_f64(null_percent, 2)

		mut unique := map[string]bool{}
		for v in values {
			unique[v] = true
		}
		unique_count := unique.len

		mut info := map[string]json2.Any{}
		info['dtype'] = json2.Any('object')
		info['null_count'] = json2.Any(null_count)
		info['null_percent'] = json2.Any(null_percent)
		info['unique_count'] = json2.Any(unique_count)

		if null_count > 0 {
			issues << "Column '${column}' has ${null_count} null values (${fmt_f64(null_percent, 2)}%)."
		}
		if row_count > 0 && unique_count == 1 {
			issues << "Column '${column}' contains only one unique non-null value."
		}
		if row_count > 0 && unique_count == row_count {
			info['is_unique'] = json2.Any(true)
		}

		// numeric detection
		mut numeric_ok := true
		mut numeric_values := []f64{}
		for v in values {
			parsed := parse_float(v) or {
				numeric_ok = false
				break
			}
			if !is_finite(parsed) {
				numeric_ok = false
				break
			}
			numeric_values << parsed
		}
		if numeric_ok && values.len > 0 {
			info['dtype'] = json2.Any('float64')
			mut minimum := numeric_values[0]
			mut maximum := numeric_values[0]
			mut total := 0.0
			for v in numeric_values {
				if v < minimum {
					minimum = v
				}
				if v > maximum {
					maximum = v
				}
				total += v
			}
			mean := total / f64(numeric_values.len)
			info['min'] = json2.Any(minimum)
			info['max'] = json2.Any(maximum)
			info['mean'] = json2.Any(mean)
		} else if values.len > 0 {
			mut samples := []json2.Any{}
			limit := if values.len < 3 { values.len } else { 3 }
			for i in 0 .. limit {
				samples << json2.Any(values[i])
			}
			info['sample_values'] = json2.Any(samples)
		}
		schema[column] = json2.Any(info)
	}
	return schema, issues
}

pub fn xlsx_parse_sheets(data []u8) !map[string][][]string {
	entries := zip_read_all(data)!
	mut shared_strings := []string{}
	if ss_xml := entries['xl/sharedStrings.xml'] {
		shared_strings = parse_shared_strings(ss_xml)
	}
	workbook_xml := entries['xl/workbook.xml'] or { return error('workbook.xml not found in xlsx') }
	sheet_names := parse_workbook_sheets(workbook_xml)
	mut out := map[string][][]string{}
	for name in sheet_names {
		file := 'xl/worksheets/sheet' + '${sheet_names.index(name) + 1}' + '.xml'
		sheet_xml := entries[file] or { continue }
		out[name] = parse_sheet_xml(sheet_xml, shared_strings)
	}
	if out.len == 0 {
		return error('xlsx contains no readable sheets')
	}
	return out
}

fn parse_shared_strings(xml_data []u8) []string {
	text := xml_data.bytestr()
	mut out := []string{}
	mut pos := 0
	for {
		open_idx := text.index_after('<si>', pos) or { break }
		close_idx := text.index_after('</si>', open_idx + 4) or { break }
		item := text[open_idx + 4..close_idx]
		mut sb := strings.new_builder(64)
		mut p := 0
		for {
			t_idx := item.index_after('<t', p) or { break }
			gt := item.index_after('>', t_idx) or { break }
			t_end := item.index_after('</t>', gt + 1) or { break }
			sb.write_string(item[gt + 1..t_end])
			p = t_end + 4
		}
		out << html_entity_decode(sb.str())
		pos = close_idx + 5
	}
	return out
}

fn parse_workbook_sheets(xml_data []u8) []string {
	text := xml_data.bytestr()
	mut out := []string{}
	mut pos := 0
	for {
		open_idx := text.index_after('<sheet ', pos) or { break }
		end_idx := text.index_after('>', open_idx) or { break }
		tag := text[open_idx..end_idx]
		name := attr_value(tag, 'name')
		if name != '' {
			out << name
		}
		pos = end_idx + 1
	}
	return out
}

fn attr_value(tag string, name string) string {
	needle := ' ${name}="'
	idx := tag.index(needle) or { return '' }
	rest := tag[idx + needle.len..]
	end := rest.index('"') or { return '' }
	return html_entity_decode(rest[..end])
}

fn parse_sheet_xml(xml_data []u8, shared_strings []string) [][]string {
	text := xml_data.bytestr()
	mut rows := [][]string{}
	mut row_start := 0
	for {
		row_open := text.index_after('<row ', row_start) or { text.index_after('<row>', row_start) or { break } }
		row_close := text.index_after('</row>', row_open) or { break }
		row_xml := text[row_open..row_close]
		mut cells := map[int]string{}
		mut max_col := -1
		mut cell_pos := 0
		for {
			c_open := row_xml.index_after('<c ', cell_pos) or { row_xml.index_after('<c>', cell_pos) or { break } }
			c_end := row_xml.index_after('>', c_open) or { break }
			c_tag := row_xml[c_open..c_end]
			ref := attr_value(c_tag, 'r')
			col_index := column_ref_to_index(ref)
			mut value := ''
			v_open := row_xml.index_after('<v>', c_end) or { -1 }
			if v_open >= 0 && v_open < row_close {
				v_end := row_xml.index_after('</v>', v_open) or { -1 }
				if v_end >= 0 && v_end < row_close {
					value = row_xml[v_open + 3..v_end]
				}
			}
			t_type := attr_value(c_tag, 't')
			if t_type == 's' {
				idx := parse_int(value) or { -1 }
				if idx >= 0 && idx < shared_strings.len {
					value = shared_strings[idx]
				}
			} else if t_type == 'inlineStr' {
				is_open := row_xml.index_after('<is>', c_end) or { -1 }
				if is_open >= 0 {
					is_end := row_xml.index_after('</is>', is_open) or { -1 }
					if is_end >= 0 {
						txt := row_xml[is_open..is_end]
						t_open := txt.index('<t>') or { -1 }
						t_close := txt.index('</t>') or { -1 }
						if t_open >= 0 && t_close >= 0 {
							value = txt[t_open + 3..t_close]
						}
					}
				}
			} else if t_type == 'b' {
				value = if value == '1' { 'True' } else { 'False' }
			}
			if col_index >= 0 {
				cells[col_index] = html_entity_decode(value)
				if col_index > max_col {
					max_col = col_index
				}
			}
			cell_pos = c_end + 1
		}
		if max_col >= 0 {
			mut out_row := []string{len: max_col + 1}
			for i in 0 .. out_row.len {
				out_row[i] = ''
			}
			for k, v in cells {
				out_row[k] = v
			}
			rows << out_row
		}
		row_start = row_close + 6
	}
	return rows
}

fn column_ref_to_index(ref string) int {
	mut letters := ''
	for c in ref {
		if (c >= `A` && c <= `Z`) || (c >= `a` && c <= `z`) {
			letters += c.ascii_str().to_upper()
		} else {
			break
		}
	}
	if letters == '' {
		return -1
	}
	mut idx := 0
	for c in letters {
		idx = idx * 26 + (int(c) - int(`A`) + 1)
	}
	return idx - 1
}

pub fn xlsx_to_text(sheets map[string][][]string) string {
	mut parts := []string{}
	for name, rows in sheets {
		mut lines := []string{}
		lines << 'Sheet: ${name}'
		for row in rows {
			lines << row.join('\t')
		}
		parts << lines.join('\n')
	}
	return parts.join('\n\n')
}

pub fn xlsx_table_infos(sheets map[string][][]string) []json2.Any {
	mut out := []json2.Any{}
	for name, rows in sheets {
		columns := if rows.len > 0 { rows[0] } else { []string{} }
		mut preview := []json2.Any{}
		limit := if rows.len < 6 { rows.len } else { 6 }
		for i in 1 .. limit {
			row := rows[i]
			mut rec := map[string]json2.Any{}
			for c, col in columns {
				val := if c < row.len { row[c] } else { '' }
				rec[col] = json2.Any(val)
			}
			preview << json2.Any(rec)
		}
		mut info := map[string]json2.Any{}
		info['sheet_name'] = json2.Any(name)
		info['rows'] = json2.Any(if rows.len > 0 { rows.len - 1 } else { 0 })
		info['cols'] = json2.Any(columns.len)
		info['columns'] = json2.Any(strings_to_any(columns))
		info['preview'] = json2.Any(preview)
		out << json2.Any(info)
	}
	return out
}

pub fn strings_to_any(arr []string) []json2.Any {
	mut out := []json2.Any{}
	for v in arr {
		out << json2.Any(v)
	}
	return out
}
