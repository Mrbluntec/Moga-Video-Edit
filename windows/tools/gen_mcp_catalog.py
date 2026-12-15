#!/usr/bin/env python3
"""Extracts the MCP tool declarations of the Mac app (MCPTools.swift, MCPExtras.swift) into
windows/src/mcp/tools.json, so the Windows server declares the same names, titles, descriptions
and parameters. Run from anywhere:  python windows/tools/gen_mcp_catalog.py"""
import json, re, sys, pathlib

root = pathlib.Path(__file__).resolve().parents[2]
mcp = root / "MogaVideoEdit" / "MCP"
out = root / "windows" / "src" / "mcp" / "tools.json"

def split_top(s):
    """Split on commas at depth 0, respecting strings."""
    parts, depth, cur, i, instr = [], 0, [], 0, False
    while i < len(s):
        c = s[i]
        if instr:
            cur.append(c)
            if c == '\\': cur.append(s[i+1]); i += 1
            elif c == '"': instr = False
        else:
            if c == '"': instr = True; cur.append(c)
            elif c in '([{': depth += 1; cur.append(c)
            elif c in ')]}': depth -= 1; cur.append(c)
            elif c == ',' and depth == 0: parts.append(''.join(cur).strip()); cur = []
            else: cur.append(c)
        i += 1
    if ''.join(cur).strip(): parts.append(''.join(cur).strip())
    return parts

def find_close(s, start):
    depth, instr, i = 0, False, start
    while i < len(s):
        c = s[i]
        if instr:
            if c == '\\': i += 1
            elif c == '"': instr = False
        else:
            if c == '"': instr = True
            elif c in '([{': depth += 1
            elif c in ')]}':
                depth -= 1
                if depth == 0: return i
        i += 1
    raise ValueError

def unq(s):
    s = s.strip()
    if s.startswith('"') and s.endswith('"'):
        return json.loads('"' + s[1:-1].replace('\\(', '(') + '"') if '\\u' not in s else s[1:-1]
    return s

def swift_str(parts_text):
    # concatenations "a" + "b" or multi-line; take every quoted literal
    return ''.join(re.findall(r'"((?:[^"\\]|\\.)*)"', parts_text)).replace('\\"', '"').replace('\\n', '\n').replace('\\\\', '\\')

def prop_schema(v):
    v = v.strip()
    m = re.match(r'^(num|n)\((.*)\)$', v, re.S)
    if m: return {"type": "number", "description": swift_str(m.group(2))}
    m = re.match(r'^(str|s)\((.*)\)$', v, re.S)
    if m: return {"type": "string", "description": swift_str(m.group(2))}
    m = re.match(r'^b\((.*)\)$', v, re.S)
    if m: return {"type": "boolean", "description": swift_str(m.group(1))}
    m = re.match(r'^a\((.*)\)$', v, re.S)
    if m: return {"type": "array", "items": {"type": "string"}, "description": swift_str(m.group(1))}
    if v.startswith('['):
        inner = v[1:-1]
        d = {}
        t = re.search(r'"type":\s*"(\w+)"', inner)
        d["type"] = t.group(1) if t else "string"
        ds = re.search(r'"description":\s*((?:"(?:[^"\\]|\\.)*"\s*\+?\s*)+)', inner)
        if ds: d["description"] = swift_str(ds.group(1))
        en = re.search(r'"enum":\s*\[((?:\s*"[^"]*"\s*,?)+)\]', inner)
        if en: d["enum"] = re.findall(r'"([^"]*)"', en.group(1))
        if d["type"] == "array":
            it = re.search(r'"items":\s*\[\s*"type":\s*"(\w+)"', inner)
            d["items"] = {"type": it.group(1) if it else "string"}
        if re.search(r'"minimum"|"maximum"', inner): pass
        return d
    return {"type": "string"}

def parse_props(text):
    text = text.strip()
    if text in ('[:]', ''): return {}
    inner = text[1:-1]
    props = {}
    for item in split_top(inner):
        m = re.match(r'^"([^"]+)"\s*:\s*(.*)$', item, re.S)
        if m: props[m.group(1)] = prop_schema(m.group(2))
    return props

def parse_required(text):
    return re.findall(r'"([^"]+)"', text)

tools = []
for fname, fn in (("MCPTools.swift", "tool"), ("MCPExtras.swift", "t")):
    src = (mcp / fname).read_text(encoding="utf-8")
    for m in re.finditer(r'(?<![\w.])' + fn + r'\("([a-z_0-9]+)"\s*,', src):
        start = src.index('(', m.start())
        end = find_close(src, start)
        args = split_top(src[start+1:end])
        name = unq(args[0]); title = unq(args[1])
        desc = swift_str(args[2]) if len(args) > 2 else ""
        props, req, ro = {}, [], False
        for a in args[3:]:
            if a.startswith('required:'): req = parse_required(a[9:])
            elif a.startswith('readOnly:'): ro = 'true' in a
            elif a.startswith('props:'): props = parse_props(a[6:])
            elif a.startswith('[') : props = parse_props(a)
        tools.append({"name": name, "title": title, "description": desc,
                      "inputSchema": {"type": "object", "properties": props, "required": req},
                      "annotations": {"readOnlyHint": ro, "destructiveHint": False, "openWorldHint": False}})
names = [t["name"] for t in tools]
assert len(names) == len(set(names)), [n for n in names if names.count(n) > 1]
out.write_text(json.dumps(tools, indent=1, ensure_ascii=False), encoding="utf-8")
print(len(tools), "tools ->", out)
