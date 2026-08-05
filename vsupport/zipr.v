module vsupport

import compress.deflate
import encoding.binary as encbin

// Minimal ZIP archive reader supporting stored and deflate-compressed
// entries, reading the central directory.

pub struct ZipEntry {
pub:
	name   string
	data   []u8
	method int
}

pub fn zip_read_all(data []u8) !map[string][]u8 {
	entries := zip_entries(data)!
	mut out := map[string][]u8{}
	for e in entries {
		out[e.name] = e.data
	}
	return out
}

pub fn zip_entries(data []u8) ![]ZipEntry {
	if data.len < 22 {
		return error('not a zip archive')
	}
	// locate end-of-central-directory record
	mut eocd := -1
	for i := data.len - 22; i >= 0; i-- {
		if data[i] == 0x50 && data[i + 1] == 0x4b && data[i + 2] == 0x05 && data[i + 3] == 0x06 {
			eocd = i
			break
		}
	}
	if eocd < 0 {
		return error('zip end-of-central-directory not found')
	}
	total_entries := int(encbin.little_endian_u16(data[eocd + 10..eocd + 12]))
	cd_offset := int(encbin.little_endian_u32(data[eocd + 16..eocd + 20]))

	mut out := []ZipEntry{}
	mut pos := cd_offset
	for _ in 0 .. total_entries {
		if pos + 46 > data.len {
			break
		}
		if !(data[pos] == 0x50 && data[pos + 1] == 0x4b && data[pos + 2] == 0x01 && data[pos + 3] == 0x02) {
			break
		}
		method := int(encbin.little_endian_u16(data[pos + 10..pos + 12]))
		compressed_size := int(encbin.little_endian_u32(data[pos + 20..pos + 24]))
		name_len := int(encbin.little_endian_u16(data[pos + 28..pos + 30]))
		extra_len := int(encbin.little_endian_u16(data[pos + 30..pos + 32]))
		comment_len := int(encbin.little_endian_u16(data[pos + 32..pos + 34]))
		local_offset := int(encbin.little_endian_u32(data[pos + 42..pos + 46]))
		name := data[pos + 46..pos + 46 + name_len].bytestr()

		mut data_start := local_offset
		if data_start + 30 <= data.len && data[data_start] == 0x50 && data[data_start + 1] == 0x4b && data[data_start + 2] == 0x03 && data[data_start + 3] == 0x04 {
			l_name_len := int(encbin.little_endian_u16(data[data_start + 26..data_start + 28]))
			l_extra_len := int(encbin.little_endian_u16(data[data_start + 28..data_start + 30]))
			data_start += 30 + l_name_len + l_extra_len
		}

		mut entry_data := []u8{}
		if compressed_size > 0 {
			raw := data[data_start..data_start + compressed_size]
			if method == 0 {
				entry_data = raw.clone()
			} else if method == 8 {
				entry_data = deflate.decompress_raw_with_consumed(raw)!.decoded.clone()
			} else {
				// unsupported compression method; store empty
				entry_data = []u8{}
			}
		}
		out << ZipEntry{
			name: name
			data: entry_data
			method: method
		}
		pos += 46 + name_len + extra_len + comment_len
	}
	return out
}

pub fn zip_has_entry(entries map[string][]u8, name string) bool {
	return name in entries
}

pub fn u16_le(b []u8) u16 {
	return encbin.little_endian_u16(b)
}
