package ir

// Canonical JSON serialisation of a Module. Deterministic: fixed key order,
// declaration order for lists, no maps, no floating point.

import "core:fmt"
import "core:strings"

fmt_span :: proc(s: Source_Span, allocator := context.temp_allocator) -> string {
    return fmt.aprintf("%s:%d:%d-%d:%d", s.file, s.start_line, s.start_col, s.end_line, s.end_col, allocator = allocator)
}

format_diagnostic :: proc(d: Diagnostic, allocator := context.temp_allocator) -> string {
    kind := "warning" if d.code == .W_ALWAYS_FAULTS else "error"
    return fmt.aprintf("%s:%d:%d: %s[%v]: %s", d.span.file, d.span.start_line, d.span.start_col, kind, d.code, d.message, allocator = allocator)
}

@(private = "file")
Json :: struct {
    b:     strings.Builder,
    depth: int,
    count: [64]int, // elements written in each open container
}

@(private = "file")
j_indent :: proc(j: ^Json) {
    strings.write_byte(&j.b, '\n')
    for _ in 0 ..< j.depth {
        strings.write_string(&j.b, "  ")
    }
}

@(private = "file")
j_elem :: proc(j: ^Json) {
    if j.count[j.depth] > 0 {
        strings.write_byte(&j.b, ',')
    }
    j.count[j.depth] += 1
    j_indent(j)
}

@(private = "file")
j_open :: proc(j: ^Json, ch: byte) {
    strings.write_byte(&j.b, ch)
    j.depth += 1
    j.count[j.depth] = 0
}

@(private = "file")
j_close :: proc(j: ^Json, ch: byte) {
    had := j.count[j.depth] > 0
    j.depth -= 1
    if had {
        j_indent(j)
    }
    strings.write_byte(&j.b, ch)
}

@(private = "file")
j_str_raw :: proc(j: ^Json, s: string) {
    strings.write_byte(&j.b, '"')
    for i in 0 ..< len(s) {
        ch := s[i]
        switch ch {
        case '"':  strings.write_string(&j.b, `\"`)
        case '\\': strings.write_string(&j.b, `\\`)
        case '\n': strings.write_string(&j.b, `\n`)
        case '\t': strings.write_string(&j.b, `\t`)
        case '\r': strings.write_string(&j.b, `\r`)
        case:
            if ch < 0x20 {
                fmt.sbprintf(&j.b, "\\u%04x", int(ch))
            } else {
                strings.write_byte(&j.b, ch)
            }
        }
    }
    strings.write_byte(&j.b, '"')
}

// "key": prefix inside an object
@(private = "file")
j_key :: proc(j: ^Json, key: string) {
    j_elem(j)
    j_str_raw(j, key)
    strings.write_string(&j.b, ": ")
}

@(private = "file")
j_kv_str :: proc(j: ^Json, key, val: string) {
    j_key(j, key)
    j_str_raw(j, val)
}

@(private = "file")
j_kv_int :: proc(j: ^Json, key: string, val: i128) {
    j_key(j, key)
    fmt.sbprintf(&j.b, "%v", val)
}

@(private = "file")
j_kv_bool :: proc(j: ^Json, key: string, val: bool) {
    j_key(j, key)
    strings.write_string(&j.b, "true" if val else "false")
}

@(private = "file")
j_kv_span :: proc(j: ^Json, s: Source_Span) {
    j_kv_str(j, "span", fmt_span(s))
}

@(private = "file")
j_obj_in_key :: proc(j: ^Json, key: string) {
    j_key(j, key)
    j_open(j, '{')
}

@(private = "file")
j_arr_in_key :: proc(j: ^Json, key: string) {
    j_key(j, key)
    j_open(j, '[')
}

@(private = "file")
j_obj_elem :: proc(j: ^Json) {
    j_elem(j)
    j_open(j, '{')
}

@(private = "file")
j_type :: proc(j: ^Json, key: string, t: Type) {
    j_kv_str(j, key, type_string(t))
}

module_to_json :: proc(m: ^Module, allocator := context.allocator) -> string {
    j := Json{}
    j.b = strings.builder_make(allocator)
    j_open(&j, '{')
    j_kv_str(&j, "format", "raven-ir/1")
    j_kv_str(&j, "package", m.package_name)
    j_kv_str(&j, "default_overflow", m.default_mode == .Checked ? "Checked" : "Wrap")

    j_arr_in_key(&j, "files")
    for f in m.files {
        j_obj_elem(&j)
        j_kv_str(&j, "name", f.name)
        j_kv_str(&j, "sha256", f.sha256)
        j_close(&j, '}')
    }
    j_close(&j, ']')

    j_arr_in_key(&j, "enums")
    for e in m.enums {
        j_obj_elem(&j)
        j_kv_str(&j, "name", e.name)
        j_kv_str(&j, "backing", int_name(e.backing))
        j_kv_span(&j, e.span)
        j_arr_in_key(&j, "members")
        for mem in e.members {
            j_obj_elem(&j)
            j_kv_str(&j, "name", mem.name)
            j_kv_int(&j, "value", mem.value)
            j_kv_span(&j, mem.span)
            j_close(&j, '}')
        }
        j_close(&j, ']')
        j_close(&j, '}')
    }
    j_close(&j, ']')

    j_arr_in_key(&j, "structs")
    for s in m.structs {
        j_obj_elem(&j)
        j_kv_str(&j, "name", s.name)
        j_kv_span(&j, s.span)
        j_arr_in_key(&j, "fields")
        for f in s.fields {
            j_obj_elem(&j)
            j_kv_str(&j, "name", f.name)
            j_type(&j, "type", f.type)
            j_kv_span(&j, f.span)
            j_close(&j, '}')
        }
        j_close(&j, ']')
        j_close(&j, '}')
    }
    j_close(&j, ']')

    j_arr_in_key(&j, "consts")
    for c in m.consts {
        j_obj_elem(&j)
        j_kv_str(&j, "name", c.name)
        j_type(&j, "type", c.type)
        j_kv_int(&j, "value", c.value)
        j_kv_span(&j, c.span)
        j_close(&j, '}')
    }
    j_close(&j, ']')

    j_arr_in_key(&j, "procs")
    for &p in m.procs {
        j_proc(&j, &p)
    }
    j_close(&j, ']')

    j_arr_in_key(&j, "diagnostics")
    for d in m.diags {
        j_obj_elem(&j)
        j_kv_str(&j, "code", fmt.tprintf("%v", d.code))
        j_kv_span(&j, d.span)
        j_kv_str(&j, "message", d.message)
        j_close(&j, '}')
    }
    j_close(&j, ']')
    j_close(&j, '}')
    strings.write_byte(&j.b, '\n')
    return strings.to_string(j.b)
}

@(private = "file")
j_proc :: proc(j: ^Json, p: ^Proc_Decl) {
    j_obj_elem(j)
    j_kv_str(j, "name", p.name)
    j_kv_str(j, "kind", p.kind == .Pure ? "Pure" : "State_Update")
    if p.kind == .State_Update {
        j_kv_str(j, "state_type", p.state_type)
        j_kv_str(j, "state_param", p.state_name)
    }
    j_kv_str(j, "overflow", p.mode == .Checked ? "Checked" : "Wrap")
    j_kv_span(j, p.span)
    j_arr_in_key(j, "params")
    for i in 0 ..< p.param_count {
        l := p.locals[i]
        j_obj_elem(j)
        j_kv_int(j, "id", i128(l.id))
        j_kv_str(j, "name", l.name)
        j_type(j, "type", l.type)
        j_close(j, '}')
    }
    j_close(j, ']')
    if p.has_result {
        j_type(j, "result", p.result)
    }
    j_arr_in_key(j, "locals")
    for i in p.param_count ..< len(p.locals) {
        l := p.locals[i]
        j_obj_elem(j)
        j_kv_int(j, "id", i128(l.id))
        j_kv_str(j, "name", l.name)
        j_type(j, "type", l.type)
        j_close(j, '}')
    }
    j_close(j, ']')
    j_arr_in_key(j, "calls")
    for c in p.callees {
        j_obj_elem(j)
        j_kv_str(j, "callee", c.callee)
        j_kv_span(j, c.span)
        j_close(j, '}')
    }
    j_close(j, ']')
    j_arr_in_key(j, "obligations")
    for ob in collect_proc_obligations(p, context.temp_allocator) {
        j_obj_elem(j)
        j_kv_str(j, "kind", fmt.tprintf("%v", ob.kind))
        j_type(j, "type", ob.type)
        j_kv_span(j, ob.span)
        j_close(j, '}')
    }
    j_close(j, ']')
    j_arr_in_key(j, "body")
    j_stmts(j, p.body)
    j_close(j, ']')
    j_close(j, '}')
}

@(private = "file")
j_stmts :: proc(j: ^Json, stmts: []^Stmt) {
    for s in stmts {
        j_stmt(j, s)
    }
}

@(private = "file")
j_place :: proc(j: ^Json, key: string, p: Place) {
    j_obj_in_key(j, key)
    j_kv_str(j, "root", p.root == .State ? "state" : "local")
    if p.root == .Local {
        j_kv_int(j, "local", i128(p.local))
    }
    j_arr_in_key(j, "path")
    for f in p.path {
        j_elem(j)
        j_str_raw(j, f)
    }
    j_close(j, ']')
    j_type(j, "type", p.type)
    j_close(j, '}')
}

@(private = "file")
j_stmt :: proc(j: ^Json, s: ^Stmt) {
    j_obj_elem(j)
    switch n in s.node {
    case Local_Decl:
        j_kv_str(j, "stmt", "local")
        j_kv_int(j, "local", i128(n.local))
        j_expr_in_key(j, "init", n.init)
    case Assign:
        j_kv_str(j, "stmt", "assign")
        j_place(j, "target", n.target)
        j_expr_in_key(j, "value", n.value)
    case If_Stmt:
        j_kv_str(j, "stmt", "if")
        j_expr_in_key(j, "cond", n.cond)
        j_arr_in_key(j, "then")
        j_stmts(j, n.then_body)
        j_close(j, ']')
        j_arr_in_key(j, "else")
        j_stmts(j, n.else_body)
        j_close(j, ']')
    case Switch_Stmt:
        j_kv_str(j, "stmt", "switch")
        j_expr_in_key(j, "subject", n.subject)
        j_arr_in_key(j, "cases")
        for sc in n.cases {
            j_obj_elem(j)
            j_kv_bool(j, "default", sc.is_default)
            j_arr_in_key(j, "values")
            for v in sc.values {
                j_elem(j)
                fmt.sbprintf(&j.b, "%v", v)
            }
            j_close(j, ']')
            j_arr_in_key(j, "labels")
            for l in sc.labels {
                j_elem(j)
                j_str_raw(j, l)
            }
            j_close(j, ']')
            j_kv_span(j, sc.span)
            j_arr_in_key(j, "body")
            j_stmts(j, sc.body)
            j_close(j, ']')
            j_close(j, '}')
        }
        j_close(j, ']')
    case Return_Stmt:
        j_kv_str(j, "stmt", "return")
        if n.value != nil {
            j_expr_in_key(j, "value", n.value)
        }
    case Update_Call:
        j_kv_str(j, "stmt", "update_call")
        j_kv_str(j, "callee", n.callee)
        j_kv_int(j, "dest", i128(n.dest))
        j_arr_in_key(j, "args")
        for a in n.args {
            j_expr_elem(j, a)
        }
        j_close(j, ']')
    case Block:
        j_kv_str(j, "stmt", "block")
        j_arr_in_key(j, "body")
        j_stmts(j, n.body)
        j_close(j, ']')
    }
    j_kv_span(j, s.span)
    j_close(j, '}')
}

@(private = "file")
j_expr_in_key :: proc(j: ^Json, key: string, e: ^Expr) {
    j_key(j, key)
    j_open(j, '{')
    j_expr_body(j, e)
    j_close(j, '}')
}

@(private = "file")
j_expr_elem :: proc(j: ^Json, e: ^Expr) {
    j_elem(j)
    j_open(j, '{')
    j_expr_body(j, e)
    j_close(j, '}')
}

@(private = "file")
j_expr_body :: proc(j: ^Json, e: ^Expr) {
    switch n in e.node {
    case Int_Lit:
        j_kv_str(j, "expr", "int")
        j_kv_int(j, "value", n.value)
    case Bool_Lit:
        j_kv_str(j, "expr", "bool")
        j_kv_bool(j, "value", n.value)
    case Enum_Lit:
        j_kv_str(j, "expr", "enum")
        j_kv_str(j, "enum", n.enum_name)
        j_kv_str(j, "member", n.member)
        j_kv_int(j, "value", n.value)
    case Const_Ref:
        j_kv_str(j, "expr", "const")
        j_kv_str(j, "name", n.name)
        j_kv_int(j, "value", n.value)
    case Local_Ref:
        j_kv_str(j, "expr", "local")
        j_kv_int(j, "id", i128(n.id))
        j_kv_str(j, "name", n.name)
    case State_Read:
        j_kv_str(j, "expr", "state")
    case Field_Read:
        j_kv_str(j, "expr", "field")
        j_kv_str(j, "field", n.field)
        j_expr_in_key(j, "base", n.base)
    case Unary:
        j_kv_str(j, "expr", "unary")
        j_kv_str(j, "op", fmt.tprintf("%v", n.op))
        if n.op == .Neg {
            j_kv_str(j, "overflow", n.mode == .Checked ? "Checked" : "Wrap")
        }
        j_expr_in_key(j, "operand", n.operand)
    case Binary:
        j_kv_str(j, "expr", "binary")
        j_kv_str(j, "op", fmt.tprintf("%v", n.op))
        if n.op == .Add || n.op == .Sub || n.op == .Mul {
            j_kv_str(j, "overflow", n.mode == .Checked ? "Checked" : "Wrap")
        }
        if n.guards != {} {
            j_arr_in_key(j, "guards")
            for g in Guard {
                if g in n.guards {
                    j_elem(j)
                    j_str_raw(j, fmt.tprintf("%v", g))
                }
            }
            j_close(j, ']')
        }
        j_expr_in_key(j, "left", n.left)
        j_expr_in_key(j, "right", n.right)
    case Cast:
        j_kv_str(j, "expr", "cast")
        j_expr_in_key(j, "operand", n.operand)
    case Call:
        j_kv_str(j, "expr", "call")
        j_kv_str(j, "callee", n.callee)
        j_arr_in_key(j, "args")
        for a in n.args {
            j_expr_elem(j, a)
        }
        j_close(j, ']')
    case Builtin_Call:
        j_kv_str(j, "expr", "builtin")
        j_kv_str(j, "name", fmt.tprintf("%v", n.builtin))
        j_arr_in_key(j, "args")
        for a in n.args {
            j_expr_elem(j, a)
        }
        j_close(j, ']')
    case Struct_Lit:
        j_kv_str(j, "expr", "struct")
        j_arr_in_key(j, "fields")
        for f in n.fields {
            j_obj_elem(j)
            j_kv_str(j, "name", f.name)
            j_expr_in_key(j, "value", f.value)
            j_close(j, '}')
        }
        j_close(j, ']')
    }
    j_type(j, "type", e.type)
    j_kv_span(j, e.span)
}
