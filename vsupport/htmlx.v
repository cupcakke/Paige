module vsupport

// A lightweight, dependency-free HTML parser providing the subset of
// BeautifulSoup behaviour used by the research and browser workers:
// tag lookups, CSS class selectors, text extraction and node removal.

pub struct HtmlNode {
pub mut:
	tag      string
	attrs    map[string]string
	children []&HtmlNode
	text     string
	parent   &HtmlNode = unsafe { nil }
}

const void_elements = ['area', 'base', 'br', 'col', 'embed', 'hr', 'img', 'input', 'link', 'meta', 'param', 'source', 'track', 'wbr']

const raw_text_elements = ['script', 'style', 'textarea', 'title', 'noscript', 'template']

pub fn html_parse(doc string) &HtmlNode {
	mut root := &HtmlNode{tag: '#root'}
	parse_html_into(doc, root)
	return root
}

fn parse_html_into(doc string, root &HtmlNode) {
	mut stack := []&HtmlNode{}
	stack << root
	mut i := 0
	text := doc
	n := text.len
	for i < n {
		c := text[i]
		if c == `<` {
			// comment
			if i + 3 < n && text[i..i + 4] == '<!--' {
				end := text.index_after('-->', i + 4) or { n }
				i = end + 3
				continue
			}
			// doctype
			if i + 8 < n && text[i..i + 9].to_lower() == '<!doctype' {
				end := text.index_after('>', i) or { n }
				i = end + 1
				continue
			}
			// closing tag
			if i + 1 < n && text[i + 1] == `/` {
				end := text.index_after('>', i) or { n }
				tag_name := text[i + 2..end].trim_space().split(' ')[0].to_lower()
				close_tag(mut stack, tag_name)
				i = end + 1
				continue
			}
			// opening tag
			end := text.index_after('>', i) or { n }
			if end - i > 4096 {
				i++
				continue
			}
			tag_text := text[i + 1..end]
			space := tag_text.index(' ') or { tag_text.len }
			tag_name := tag_text[..space].to_lower()
			attrs := parse_attrs(tag_text[space..])
			if tag_name != '' {
				mut parent := stack[stack.len - 1]
				mut node := &HtmlNode{
					tag: tag_name
					attrs: attrs
					parent: parent
				}
				parent.children << node
				if tag_name !in void_elements {
					stack << node
				}
				if tag_name in raw_text_elements {
					// consume raw text until matching close tag
					close_pattern := '</' + tag_name
					close_idx := text.index_after(close_pattern, end + 1) or { n }
					raw_text := text[end + 1..close_idx]
					node.text = raw_text
					// skip to after the closing tag
					close_end := text.index_after('>', close_idx) or { n }
					close_tag(mut stack, tag_name)
					i = close_end + 1
					continue
				}
			}
			i = end + 1
			continue
		}
		// text content
		next_lt := text.index_after('<', i) or { n }
		chunk := text[i..next_lt]
		if chunk.trim_space() != '' {
			mut parent := stack[stack.len - 1]
			parent.text += chunk
		}
		i = next_lt
	}
}

fn close_tag(mut stack []&HtmlNode, tag_name string) {
	if tag_name == '' {
		return
	}
	for idx := stack.len - 1; idx >= 1; idx-- {
		if stack[idx].tag == tag_name {
			stack = stack[..idx]
			return
		}
	}
	// unmatched close tag: pop only if it matches top of stack, else ignore
	if stack.len > 1 && stack[stack.len - 1].tag == tag_name {
		stack = stack[..stack.len - 1]
	}
}

fn parse_attrs(s string) map[string]string {
	mut attrs := map[string]string{}
	mut i := 0
	n := s.len
	for i < n {
		for i < n && (s[i] == ` ` || s[i] == `\t` || s[i] == `\n` || s[i] == `\r`) {
			i++
		}
		if i >= n {
			break
		}
		// attribute name
		name_start := i
		for i < n && s[i] != `=` && s[i] != ` ` && s[i] != `\t` && s[i] != `\n` && s[i] != `\r` {
			i++
		}
		if i >= n {
			attrs[s[name_start..i].to_lower()] = ''
			break
		}
		name := s[name_start..i].to_lower()
		if s[i] != `=` {
			attrs[name] = ''
			continue
		}
		i++ // skip '='
		for i < n && (s[i] == ` ` || s[i] == `\t`) {
			i++
		}
		if i >= n {
			attrs[name] = ''
			break
		}
		mut value := ''
		if s[i] == `"` || s[i] == `'` {
			quote := s[i]
			i++
			val_start := i
			for i < n && s[i] != quote {
				i++
			}
			value = s[val_start..i]
			if i < n {
				i++
			}
		} else {
			val_start := i
			for i < n && s[i] != ` ` && s[i] != `\t` && s[i] != `\n` && s[i] != `\r` {
				i++
			}
			value = s[val_start..i]
		}
		attrs[name] = html_entity_decode(value)
	}
	return attrs
}

pub fn html_entity_decode(s string) string {
	mut out := s
	out = out.replace('&lt;', '<')
	out = out.replace('&gt;', '>')
	out = out.replace('&quot;', '"')
	out = out.replace('&#39;', "'")
	out = out.replace('&amp;', '&')
	return out
}

pub fn (n &HtmlNode) get_attr(name string) string {
	return n.attrs[name.to_lower()] or { '' }
}

pub fn (n &HtmlNode) find(tag string) &HtmlNode {
	mut result := n.find_all(tag)
	if result.len == 0 {
		return unsafe { nil }
	}
	return result[0]
}

pub fn (n &HtmlNode) find_all(tag string) []&HtmlNode {
	mut out := []&HtmlNode{}
	if n.tag == tag {
		out << n
	}
	for child in n.children {
		out << child.find_all(tag)
	}
	return out
}

pub fn (n &HtmlNode) find_all_multi(tags []string) []&HtmlNode {
	mut out := []&HtmlNode{}
	for tag in tags {
		out << n.find_all(tag)
	}
	return out
}

pub fn (n &HtmlNode) select(sel string) []&HtmlNode {
	mut out := []&HtmlNode{}
	mut cleaned := sel.trim_space()
	if cleaned == '' {
		return out
	}
	mut tag := ''
	mut class := ''
	parts := cleaned.split('.')
	tag = parts[0].trim_space()
	if parts.len > 1 {
		class = parts[1].trim_space()
	}
	if tag == '' {
		tag = '*'
	}
	n.walk_select(tag, class, mut out)
	return out
}

fn (n &HtmlNode) walk_select(tag string, class string, mut out []&HtmlNode) {
	if (tag == '*' || n.tag == tag) && (class == '' || class in (n.get_attr('class').split(' '))) {
		out << n
	}
	for child in n.children {
		child.walk_select(tag, class, mut out)
	}
}

pub fn (n &HtmlNode) get_text(separator string, strip bool) string {
	mut parts := []string{}
	n.collect_text(mut parts)
	mut text := parts.join(separator)
	if strip {
		text = text.fields().join(' ')
	}
	return text
}

fn (n &HtmlNode) collect_text(mut parts []string) {
	if n.tag == 'script' || n.tag == 'style' || n.tag == 'noscript' || n.tag == 'template' {
		return
	}
	if n.tag != '#root' && n.text.trim_space() != '' {
		parts << n.text
	}
	for child in n.children {
		child.collect_text(mut parts)
	}
}

pub fn (n &HtmlNode) decompose() {
	if !isnil(n.parent) {
		mut siblings := []&HtmlNode{}
		for child in n.parent.children {
			if child != n {
				siblings << child
			}
		}
		unsafe {
			n.parent.children = siblings
		}
	}
	unsafe {
		n.parent = nil
	}
}

pub fn (n &HtmlNode) remove_all(tags []string) {
	to_remove := n.find_all_multi(tags)
	for node in to_remove {
		if node != n {
			node.decompose()
		}
	}
}

pub fn (n &HtmlNode) inner_text() string {
	return n.get_text(' ', true)
}

pub fn html_title(doc &HtmlNode) string {
	title_node := doc.find('title')
	if isnil(title_node) {
		return ''
	}
	return title_node.get_text(' ', true).fields().join(' ')
}
