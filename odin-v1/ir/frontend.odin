package ir

// Frontend: real Odin source -> typed, source-located IR.
//
// Parsing is done by Odin's own `core:odin/parser`; this file adds the name
// resolution and type checking of the supported fragment. Everything the
// fragment does not cover is rejected with a Diagnostic (code + file:line:col)
// rather than skipped. Expression and statement lowering is in lower.odin,
// structural rejections in checks.odin.

import "core:crypto/sha2"
import "core:encoding/hex"
import "core:fmt"
import "core:mem"
import "core:odin/ast"
import "core:odin/parser"
import "core:odin/tokenizer"
import "core:os"
import "core:slice"
import "core:strings"

Options :: struct {
    // Overflow mode of procedures without @(raven_checked) / @(raven_wrap).
    default_mode: Overflow_Mode,
}

Source_File :: struct {
    name: string,
    src:  string,
}

Entry_Kind :: enum u8 {
    Unknown, // `Name :: Ident`, alias or constant, decided on first use
    Struct,
    Enum,
    Alias,
    Const,
    Proc,
}

Resolve_State :: enum u8 {
    Unresolved,
    Resolving,
    Done,
}

Entry :: struct {
    name:       string,
    kind:       Entry_Kind,
    vd:         ^ast.Value_Decl,
    state:      Resolve_State,
    failed:     bool,
    classifying: bool,
    type:       Type, // Alias target, Const type
    cvalue:     i128,
    proc_index: int,
    checked:    Maybe(bool), // proc attribute: true raven_checked, false raven_wrap
}

Fn :: struct {
    pi:         int,
    scopes:     [dynamic]map[string]int, // name -> local id, STATE_SLOT for the state parameter
    state_name: string,
    mode:       Overflow_Mode,
    tmp_count:  int,
}

STATE_SLOT :: -1

Ctx :: struct {
    m:         ^Module,
    entries:   [dynamic]^Entry,
    by_name:   map[string]^Entry,
    interned:  map[string]string,
    fn:        ^Fn,
    const_ctx: bool,
}

Parse_Sink :: struct {
    c: ^Ctx,
}

// ---------------------------------------------------------------- loading

load_source :: proc(name, src: string, opts := Options{}, backing := context.allocator) -> ^Module {
    files := []Source_File{{name, src}}
    return load_files(files, opts, backing)
}

// Load one .odin file or every non-test .odin file of a directory (one package).
load_path :: proc(path: string, opts := Options{}, backing := context.allocator) -> ^Module {
    arena: mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena, backing, backing)
    defer mem.dynamic_arena_destroy(&arena)
    tmp := mem.dynamic_arena_allocator(&arena)

    files: [dynamic]Source_File
    files.allocator = tmp
    io_error := ""
    if os.is_directory(path) {
        infos, err := os.read_all_directory_by_path(path, tmp)
        if err != nil {
            io_error = fmt.aprintf("cannot read directory %s", path, allocator = tmp)
        } else {
            names: [dynamic]string
            names.allocator = tmp
            for info in infos {
                if strings.has_suffix(info.name, ".odin") && !strings.has_suffix(info.name, "_test.odin") {
                    append(&names, info.name)
                }
            }
            slice.sort(names[:])
            for n in names {
                full, _ := os.join_path([]string{path, n}, tmp)
                data, rerr := os.read_entire_file_from_path(full, tmp)
                if rerr != nil {
                    io_error = fmt.aprintf("cannot read %s", full, allocator = tmp)
                    break
                }
                append(&files, Source_File{n, string(data)})
            }
            if io_error == "" && len(files) == 0 {
                io_error = fmt.aprintf("no .odin files in %s", path, allocator = tmp)
            }
        }
    } else {
        data, err := os.read_entire_file_from_path(path, tmp)
        if err != nil {
            io_error = fmt.aprintf("cannot read %s", path, allocator = tmp)
        } else {
            _, base := os.split_path(path)
            append(&files, Source_File{base, string(data)})
        }
    }
    m := load_files(files[:], opts, backing)
    if io_error != "" {
        context.allocator = m.alloc
        append(&m.diags, Diagnostic{.E_IO, Source_Span{file = strings.clone(path)}, strings.clone(io_error)})
    }
    return m
}

load_files :: proc(inputs: []Source_File, opts: Options, backing: mem.Allocator) -> ^Module {
    m := new(Module, backing)
    m.backing = backing
    m.default_mode = opts.default_mode
    mem.dynamic_arena_init(&m.arena, backing, backing)
    m.alloc = mem.dynamic_arena_allocator(&m.arena)

    ast_arena: mem.Dynamic_Arena
    mem.dynamic_arena_init(&ast_arena, backing, backing)
    defer mem.dynamic_arena_destroy(&ast_arena)
    ast_alloc := mem.dynamic_arena_allocator(&ast_arena)

    context.allocator = m.alloc
    c := new(Ctx)
    c.m = m
    c.by_name = make(map[string]^Entry)
    c.interned = make(map[string]string)

    parsed: [dynamic]^ast.File
    parse_errors := 0
    for in_file in inputs {
        sum: [sha2.DIGEST_SIZE_256]byte
        sctx: sha2.Context_256
        sha2.init_256(&sctx)
        sha2.update(&sctx, transmute([]byte)in_file.src)
        sha2.final(&sctx, sum[:])
        hexed := hex.encode(sum[:])
        append(&m.files, File_Info{strings.clone(in_file.name), string(hexed)})

        before := len(m.diags)
        if reason := build_selection_reason(in_file); reason != "" {
            diag(c, .E_UNSUPPORTED_SYNTAX,
                Source_Span{file = intern(c, in_file.name), start_line = 1, start_col = 1, end_line = 1, end_col = 1}, "%s", reason)
            parse_errors += 1
            continue
        }
        f := parse_one(c, in_file, ast_alloc)
        if len(m.diags) > before || f == nil {
            parse_errors += 1
        } else {
            append(&parsed, f)
        }
    }
    if parse_errors == 0 {
        lower_files(c, parsed[:])
    }
    finish_diags(m)
    return m
}

// Odin excludes files by `#+build` lines and by `_<os>` / `_<arch>` file name
// suffixes. The extractor does not evaluate build constraints, so it would load
// files the native package never compiles. Reject them instead.
BUILD_SUFFIXES :: []string{
    "windows", "darwin", "linux", "essence", "freebsd", "openbsd", "netbsd", "haiku", "wasi", "js", "orca",
    "freestanding", "amd64", "i386", "arm32", "arm64", "wasm32", "wasm64p32", "riscv64",
}

build_selection_reason :: proc(f: Source_File) -> string {
    stem := strings.trim_suffix(f.name, ".odin")
    if i := strings.last_index_byte(stem, '_'); i > 0 {
        suffix := stem[i + 1:]
        for s in BUILD_SUFFIXES {
            if s == suffix {
                return fmt.tprintf("file name suffix '_%s' is a build constraint, which the extractor does not evaluate", suffix)
            }
        }
        // `name_os_arch.odin`
        if j := strings.last_index_byte(stem[:i], '_'); j > 0 {
            for s in BUILD_SUFFIXES {
                if s == stem[j + 1:i] {
                    return fmt.tprintf("file name suffix '_%s' is a build constraint, which the extractor does not evaluate", stem[j + 1:i])
                }
            }
        }
    }
    // file-level directives are the `#+` lines before `package`
    rest := f.src
    for len(rest) > 0 {
        line: string
        if nl := strings.index_byte(rest, '\n'); nl >= 0 {
            line, rest = rest[:nl], rest[nl + 1:]
        } else {
            line, rest = rest, ""
        }
        t := strings.trim_space(line)
        if strings.has_prefix(t, "#+build") {
            return "a '#+build' constraint is not evaluated by the extractor"
        }
        if strings.has_prefix(t, "package") {
            break
        }
    }
    return ""
}

parse_one :: proc(c: ^Ctx, in_file: Source_File, ast_alloc: mem.Allocator) -> ^ast.File {
    sink := Parse_Sink{c}
    saved := context
    context.allocator = ast_alloc
    context.user_ptr = &sink

    pkg := new(ast.Package)
    pkg.kind = .Normal
    pkg.fullpath = in_file.name
    f := new(ast.File)
    f.pkg = pkg
    f.fullpath = in_file.name
    f.src = in_file.src
    p := parser.default_parser()
    p.err = parse_error_handler
    p.warn = parse_warning_handler
    ok := parser.parse_file(&p, f)
    context = saved
    if !ok || f.syntax_error_count > 0 || p.error_count > 0 {
        if len(c.m.diags) == 0 || !diag_in_file(c, in_file.name) {
            diag(c, .E_PARSE, Source_Span{file = intern(c, in_file.name), start_line = 1, start_col = 1, end_line = 1, end_col = 1}, "syntax error")
        }
        return nil
    }
    return f
}

diag_in_file :: proc(c: ^Ctx, name: string) -> bool {
    for d in c.m.diags {
        if d.span.file == name {
            return true
        }
    }
    return false
}

parse_error_handler :: proc(pos: tokenizer.Pos, msg: string, args: ..any) {
    sink := cast(^Parse_Sink)context.user_ptr
    c := sink.c
    text := fmt.aprintf(msg, ..args, allocator = c.m.alloc)
    append(&c.m.diags, Diagnostic{.E_PARSE, pos_span(c, pos), text})
}

parse_warning_handler :: proc(pos: tokenizer.Pos, msg: string, args: ..any) {}

pos_span :: proc(c: ^Ctx, p: tokenizer.Pos) -> Source_Span {
    return Source_Span{file = file_label(c, p.file), start_line = p.line, start_col = p.column, end_line = p.line, end_col = p.column}
}

file_label :: proc(c: ^Ctx, path: string) -> string {
    _, base := os.split_path(path)
    return intern(c, base)
}

node_span :: proc(c: ^Ctx, n: ^ast.Node) -> Source_Span {
    return Source_Span{
        file = file_label(c, n.pos.file),
        start_line = n.pos.line,
        start_col = n.pos.column,
        end_line = n.end.line,
        end_col = n.end.column,
    }
}

intern :: proc(c: ^Ctx, s: string) -> string {
    if v, ok := c.interned[s]; ok {
        return v
    }
    d := strings.clone(s, c.m.alloc)
    c.interned[d] = d
    return d
}

diag :: proc(c: ^Ctx, code: Diag_Code, span: Source_Span, format: string, args: ..any) {
    text := fmt.aprintf(format, ..args, allocator = c.m.alloc)
    append(&c.m.diags, Diagnostic{code, span, text})
}

diag_node :: proc(c: ^Ctx, code: Diag_Code, n: ^ast.Node, format: string, args: ..any) {
    diag(c, code, node_span(c, n), format, ..args)
}

finish_diags :: proc(m: ^Module) {
    slice.stable_sort_by(m.diags[:], proc(a, b: Diagnostic) -> bool {
        if a.span.file != b.span.file {
            return a.span.file < b.span.file
        }
        if a.span.start_line != b.span.start_line {
            return a.span.start_line < b.span.start_line
        }
        if a.span.start_col != b.span.start_col {
            return a.span.start_col < b.span.start_col
        }
        return a.code < b.code
    })
    // drop exact duplicates (same code and position)
    out := 0
    for i in 0 ..< len(m.diags) {
        d := m.diags[i]
        if out > 0 {
            prev := m.diags[out - 1]
            if prev.code == d.code && prev.span == d.span {
                continue
            }
        }
        m.diags[out] = d
        out += 1
    }
    resize(&m.diags, out)
}

// ---------------------------------------------------------------- drivers

lower_files :: proc(c: ^Ctx, files: []^ast.File) {
    m := c.m
    for f in files {
        if m.package_name == "" {
            m.package_name = intern(c, f.pkg_name)
        } else if m.package_name != f.pkg_name {
            diag(c, .E_PARSE, Source_Span{file = file_label(c, f.fullpath), start_line = 1, start_col = 1, end_line = 1, end_col = 1},
                "package '%s' differs from '%s'", f.pkg_name, m.package_name)
        }
    }
    for f in files {
        collect_decls(c, f)
    }
    // types and constants first, in source order (dependencies resolve first)
    for e in c.entries {
        if e.kind != .Proc {
            resolve_entry(c, e)
        }
    }
    // procedure signatures, then bodies
    for e in c.entries {
        if e.kind == .Proc {
            resolve_signature(c, e)
        }
    }
    for e in c.entries {
        if e.kind == .Proc && !e.failed {
            lower_proc_body(c, e)
        }
    }
    if len(m.diags) == 0 {
        check_recursion(c)
    }
    if len(m.diags) == 0 {
        for msg in validate_module(m) {
            diag(c, .E_INTERNAL, Source_Span{}, "%s", msg)
        }
    }
}

collect_decls :: proc(c: ^Ctx, f: ^ast.File) {
    for d in f.decls {
        #partial switch n in d.derived_stmt {
        case ^ast.Value_Decl:
            collect_value_decl(c, n)
        case ^ast.Import_Decl:
            diag_node(c, .E_IMPORT, n, "imports are not part of the verified fragment (no IO, OS or FFI)")
        case ^ast.Foreign_Import_Decl:
            diag_node(c, .E_FOREIGN, n, "foreign imports are not part of the verified fragment")
        case ^ast.Foreign_Block_Decl:
            diag_node(c, .E_FOREIGN, n, "foreign blocks are not part of the verified fragment")
        case ^ast.When_Stmt:
            diag_node(c, .E_WHEN, n, "`when` is not supported")
        case ^ast.Package_Decl:
        // handled by the parser
        case:
            diag_node(c, .E_UNSUPPORTED_SYNTAX, d, "unsupported top-level statement")
        }
    }
}

collect_value_decl :: proc(c: ^Ctx, vd: ^ast.Value_Decl) {
    if vd.is_mutable {
        diag_node(c, .E_GLOBAL_VAR, vd.names[0], "global variables are not allowed (state must be passed explicitly)")
        return
    }
    if vd.is_using {
        diag_node(c, .E_USING, vd, "`using` is not supported")
        return
    }
    if len(vd.names) != 1 || len(vd.values) != 1 {
        diag_node(c, .E_UNSUPPORTED_SYNTAX, vd, "a declaration must bind exactly one name to one value")
        return
    }
    name_ident, is_ident := vd.names[0].derived_expr.(^ast.Ident)
    if !is_ident {
        diag_node(c, .E_UNSUPPORTED_SYNTAX, vd.names[0], "unsupported declaration name")
        return
    }
    name := intern(c, name_ident.name)
    if is_reserved_name(name) {
        diag_node(c, .E_DUPLICATE_DECL, name_ident, "'%s' redeclares a universe name or compiler temporary; the verified fragment does not model shadowing it", name)
        return
    }
    entry := new(Entry)
    entry.name = name
    entry.vd = vd
    entry.proc_index = -1

    value := ast.unparen_expr(vd.values[0])
    switch v in value.derived_expr {
    case ^ast.Proc_Lit:
        entry.kind = .Proc
        check_attributes(c, vd, entry, true)
    case ^ast.Struct_Type:
        entry.kind = .Struct
        check_attributes(c, vd, entry, false)
    case ^ast.Enum_Type:
        entry.kind = .Enum
        check_attributes(c, vd, entry, false)
    case ^ast.Ident:
        entry.kind = .Unknown
        check_attributes(c, vd, entry, false)
    case ^ast.Union_Type:
        diag_node(c, .E_UNION, value, "unions are not supported")
        return
    case ^ast.Distinct_Type:
        diag_node(c, .E_UNSUPPORTED_TYPE, value, "`distinct` types are not supported")
        return
    case ^ast.Proc_Group:
        diag_node(c, .E_UNSUPPORTED_SYNTAX, value, "procedure groups are not supported")
        return
    case ^ast.Bit_Set_Type, ^ast.Bit_Field_Type, ^ast.Map_Type, ^ast.Array_Type, ^ast.Dynamic_Array_Type, ^ast.Pointer_Type,
         ^ast.Multi_Pointer_Type, ^ast.Matrix_Type, ^ast.Proc_Type, ^ast.Typeid_Type, ^ast.Helper_Type, ^ast.Poly_Type,
         ^ast.Fixed_Capacity_Dynamic_Array_Type, ^ast.Relative_Type:
        diag_node(c, .E_UNSUPPORTED_TYPE, value, "this type declaration is not part of the verified fragment")
        return
    case ^ast.Bad_Expr, ^ast.Implicit, ^ast.Undef, ^ast.Basic_Lit, ^ast.Basic_Directive, ^ast.Ellipsis, ^ast.Comp_Lit,
         ^ast.Tag_Expr, ^ast.Unary_Expr, ^ast.Binary_Expr, ^ast.Paren_Expr, ^ast.Selector_Expr, ^ast.Implicit_Selector_Expr,
         ^ast.Selector_Call_Expr, ^ast.Index_Expr, ^ast.Deref_Expr, ^ast.Slice_Expr, ^ast.Matrix_Index_Expr, ^ast.Call_Expr,
         ^ast.Field_Value, ^ast.Ternary_If_Expr, ^ast.Ternary_When_Expr, ^ast.Or_Else_Expr, ^ast.Or_Return_Expr,
         ^ast.Or_Branch_Expr, ^ast.Type_Assertion, ^ast.Type_Cast, ^ast.Auto_Cast, ^ast.Asm_Template, ^ast.Asm_Register,
         ^ast.Asm_Label, ^ast.Asm_Memory_Operand, ^ast.Asm_Register_Group:
        entry.kind = .Const
        check_attributes(c, vd, entry, false)
    case:
        diag_node(c, .E_UNSUPPORTED_SYNTAX, value, "unsupported declaration")
        return
    }
    if prev, dup := c.by_name[name]; dup {
        _ = prev
        diag_node(c, .E_DUPLICATE_DECL, name_ident, "'%s' is already declared", name)
        return
    }
    c.by_name[name] = entry
    append(&c.entries, entry)
}

// Names the frontend resolves itself before (or without) consulting scopes.
// Odin lets a program redeclare them, but the IR would read the builtin, so a
// declaration with one of these names is rejected rather than modelled.
// `_ret` is the compiler temporary of `return update_call(...)`.
is_reserved_name :: proc(name: string) -> bool {
    if _, is_int := int_kind_from_name(name); is_int {
        return true
    }
    switch name {
    case "bool", "true", "false", "nil", "_ret":
        return true
    }
    return false
}

// Only @(private) is accepted everywhere; @(raven_checked) / @(raven_wrap) select
// the overflow mode of a procedure. Values (`raven_wrap = false`) and
// contradictory modes are rejected.
check_attributes :: proc(c: ^Ctx, vd: ^ast.Value_Decl, entry: ^Entry, is_proc: bool) {
    seen_checked, seen_wrap := false, false
    for attr in vd.attributes {
        for elem in attr.elems {
            name := ""
            has_value := false
            if id, ok := elem.derived_expr.(^ast.Ident); ok {
                name = id.name
            } else if fv, ok2 := elem.derived_expr.(^ast.Field_Value); ok2 {
                has_value = true
                if id, ok3 := fv.field.derived_expr.(^ast.Ident); ok3 {
                    name = id.name
                }
            }
            switch {
            case name == "private":
            case is_proc && (name == "raven_checked" || name == "raven_wrap") && has_value:
                diag_node(c, .E_ATTRIBUTE, elem, "attribute '%s' takes no value", name)
            case is_proc && name == "raven_checked":
                seen_checked = true
                entry.checked = true
                if seen_wrap {
                    diag_node(c, .E_ATTRIBUTE, elem, "raven_checked and raven_wrap contradict each other")
                }
            case is_proc && name == "raven_wrap":
                seen_wrap = true
                entry.checked = false
                if seen_checked {
                    diag_node(c, .E_ATTRIBUTE, elem, "raven_checked and raven_wrap contradict each other")
                }
            case:
                diag_node(c, .E_ATTRIBUTE, elem, "attribute '%s' is not supported here (allowed: private, raven_checked, raven_wrap on procedures)", name)
            }
        }
    }
}

// ---------------------------------------------------------------- types

Type_Ctx :: enum u8 {
    Field,
    Param,
    Result,
    Local,
}

resolve_type :: proc(c: ^Ctx, e: ^ast.Expr, where_: Type_Ctx) -> (t: Type, ok: bool) {
    x := ast.unparen_expr(e)
    switch n in x.derived_expr {
    case ^ast.Ident:
        name := n.name
        if k, is_int := int_kind_from_name(name); is_int {
            return type_int(k), true
        }
        switch name {
        case "bool":
            return type_bool(), true
        case "int", "uint", "uintptr":
            diag_node(c, .E_PLATFORM_INT, x, "platform-dependent type '%s'; use a fixed-width type (i8..i64, u8..u64)", name)
            return {}, false
        case "f16", "f32", "f64", "f16le", "f16be", "f32le", "f32be", "f64le", "f64be":
            diag_node(c, .E_FLOAT, x, "floating point type '%s' is not supported", name)
            return {}, false
        case "string", "cstring":
            diag_node(c, .E_STRING, x, "type '%s' is not supported", name)
            return {}, false
        case "any":
            diag_node(c, .E_ANY, x, "`any` is not supported")
            return {}, false
        case "rawptr":
            diag_node(c, .E_RAW_POINTER, x, "raw pointers are not supported")
            return {}, false
        case "rune", "byte", "i128", "u128", "b8", "b16", "b32", "b64", "typeid", "complex32", "complex64", "complex128",
             "quaternion64", "quaternion128", "quaternion256":
            diag_node(c, .E_UNSUPPORTED_TYPE, x, "type '%s' is not supported", name)
            return {}, false
        }
        entry, found := c.by_name[intern(c, name)]
        if !found {
            diag_node(c, .E_UNKNOWN_TYPE, x, "unknown type '%s'", name)
            return {}, false
        }
        if entry.kind == .Unknown {
            classify_unknown(c, entry)
        }
        #partial switch entry.kind {
        case .Struct:
            if !resolve_entry(c, entry) {
                return {}, false
            }
            return Type{kind = .Struct, name = entry.name}, true
        case .Enum:
            if !resolve_entry(c, entry) {
                return {}, false
            }
            return Type{kind = .Enum, name = entry.name}, true
        case .Alias:
            if !resolve_entry(c, entry) {
                return {}, false
            }
            return entry.type, true
        }
        diag_node(c, .E_UNKNOWN_TYPE, x, "'%s' is not a type", name)
        return {}, false
    case ^ast.Pointer_Type:
        switch where_ {
        case .Field:  diag_node(c, .E_POINTER_FIELD, x, "pointer-typed struct fields are not supported")
        case .Result: diag_node(c, .E_STATE_ESCAPE, x, "a procedure must not return a pointer")
        case .Param:  diag_node(c, .E_RAW_POINTER, x, "pointer parameters other than the leading ^State are not supported")
        case .Local:  diag_node(c, .E_RAW_POINTER, x, "pointer-typed locals are not supported")
        }
        return {}, false
    case ^ast.Multi_Pointer_Type:
        diag_node(c, .E_RAW_POINTER, x, "multi-pointers are not supported")
    case ^ast.Array_Type:
        if n.len == nil {
            diag_node(c, .E_SLICE, x, "slices are not supported")
        } else {
            diag_node(c, .E_ARRAY, x, "fixed arrays are not supported yet")
        }
    case ^ast.Dynamic_Array_Type, ^ast.Fixed_Capacity_Dynamic_Array_Type:
        diag_node(c, .E_DYN_ARRAY, x, "dynamic arrays are not supported")
    case ^ast.Map_Type:
        diag_node(c, .E_MAP, x, "maps are not supported")
    case ^ast.Union_Type:
        diag_node(c, .E_UNION, x, "unions are not supported")
    case ^ast.Poly_Type:
        diag_node(c, .E_POLYMORPHIC, x, "polymorphic types are not supported")
    case ^ast.Proc_Type:
        diag_node(c, .E_PROC_VALUE, x, "procedure-typed values are not supported")
    case ^ast.Selector_Expr:
        diag_node(c, .E_UNKNOWN_TYPE, x, "package-qualified types are not supported")
    case ^ast.Struct_Type, ^ast.Enum_Type:
        diag_node(c, .E_UNSUPPORTED_TYPE, x, "anonymous struct/enum types are not supported; declare a named type")
    case ^ast.Distinct_Type:
        diag_node(c, .E_UNSUPPORTED_TYPE, x, "`distinct` types are not supported")
    case ^ast.Bad_Expr, ^ast.Implicit, ^ast.Undef, ^ast.Basic_Lit, ^ast.Basic_Directive, ^ast.Ellipsis, ^ast.Proc_Lit,
         ^ast.Comp_Lit, ^ast.Tag_Expr, ^ast.Unary_Expr, ^ast.Binary_Expr, ^ast.Paren_Expr, ^ast.Implicit_Selector_Expr,
         ^ast.Selector_Call_Expr, ^ast.Index_Expr, ^ast.Deref_Expr, ^ast.Slice_Expr, ^ast.Matrix_Index_Expr, ^ast.Call_Expr,
         ^ast.Field_Value, ^ast.Ternary_If_Expr, ^ast.Ternary_When_Expr, ^ast.Or_Else_Expr, ^ast.Or_Return_Expr,
         ^ast.Or_Branch_Expr, ^ast.Type_Assertion, ^ast.Type_Cast, ^ast.Auto_Cast, ^ast.Proc_Group, ^ast.Typeid_Type,
         ^ast.Helper_Type, ^ast.Bit_Set_Type, ^ast.Relative_Type, ^ast.Matrix_Type, ^ast.Bit_Field_Type, ^ast.Asm_Template,
         ^ast.Asm_Register, ^ast.Asm_Label, ^ast.Asm_Memory_Operand, ^ast.Asm_Register_Group:
        diag_node(c, .E_UNSUPPORTED_TYPE, x, "this is not a supported type")
    case:
        diag_node(c, .E_UNSUPPORTED_TYPE, x, "this is not a supported type")
    }
    return {}, false
}

classify_unknown :: proc(c: ^Ctx, e: ^Entry) {
    if e.kind != .Unknown {
        return
    }
    if e.classifying {
        e.kind = .Const // `A :: B`, `B :: A`: a cycle, reported when resolved
        return
    }
    e.classifying = true
    defer e.classifying = false
    id := ast.unparen_expr(e.vd.values[0]).derived_expr.(^ast.Ident)
    name := id.name
    is_type := false
    if _, ok := int_kind_from_name(name); ok {
        is_type = true
    } else if name == "bool" {
        is_type = true
    } else if other, found := c.by_name[intern(c, name)]; found {
        if other.kind == .Unknown {
            if other == e {
                e.kind = .Const // self reference; reported as a cycle when resolved
                return
            }
            classify_unknown(c, other)
        }
        is_type = other.kind == .Struct || other.kind == .Enum || other.kind == .Alias
    } else {
        // builtin type names we reject (int, f32, string, ...) are still aliases
        switch name {
        case "int", "uint", "uintptr", "f16", "f32", "f64", "string", "cstring", "any", "rawptr", "rune", "byte":
            is_type = true
        }
    }
    e.kind = is_type ? .Alias : .Const
}

resolve_entry :: proc(c: ^Ctx, e: ^Entry) -> bool {
    if e.kind == .Unknown {
        classify_unknown(c, e)
    }
    switch e.state {
    case .Done:
        return !e.failed
    case .Resolving:
        #partial switch e.kind {
        case .Struct:
            diag_node(c, .E_STRUCT_CYCLE, e.vd, "struct '%s' contains itself by value", e.name)
        case:
            diag_node(c, .E_CONST_CYCLE, e.vd, "'%s' depends on itself", e.name)
        }
        e.failed = true
        return false
    case .Unresolved:
    }
    e.state = .Resolving
    ok := false
    #partial switch e.kind {
    case .Struct: ok = lower_struct(c, e)
    case .Enum:   ok = lower_enum(c, e)
    case .Alias:  ok = lower_alias(c, e)
    case .Const:  ok = lower_const(c, e)
    case .Proc:   ok = true
    }
    e.state = .Done
    e.failed = !ok
    return ok
}

lower_alias :: proc(c: ^Ctx, e: ^Entry) -> bool {
    if e.vd.type != nil {
        diag_node(c, .E_UNSUPPORTED_SYNTAX, e.vd, "type aliases cannot have a type annotation")
        return false
    }
    t, ok := resolve_type(c, e.vd.values[0], .Local)
    if !ok {
        return false
    }
    e.type = t
    return true
}

lower_struct :: proc(c: ^Ctx, e: ^Entry) -> bool {
    st := ast.unparen_expr(e.vd.values[0]).derived_expr.(^ast.Struct_Type)
    ok := true
    if st.poly_params != nil {
        diag_node(c, .E_POLYMORPHIC, st.poly_params, "polymorphic structs are not supported")
        ok = false
    }
    if st.is_raw_union {
        diag_node(c, .E_UNION, st, "raw unions are not supported")
        ok = false
    }
    if st.is_packed || st.is_no_copy || st.is_all_or_none || st.align != nil || st.min_field_align != nil ||
       st.max_field_align != nil || len(st.where_clauses) > 0 {
        diag_node(c, .E_UNSUPPORTED_TYPE, st, "struct layout directives and where clauses are not supported")
        ok = false
    }
    fields: [dynamic]Field_Decl
    if st.fields != nil {
        for f in st.fields.list {
            if .Using in f.flags {
                diag_node(c, .E_USING, f, "`using` fields are not supported")
                ok = false
                continue
            }
            if f.flags != {} || f.tag.text != "" || f.default_value != nil || f.type == nil {
                diag_node(c, .E_UNSUPPORTED_SYNTAX, f, "unsupported struct field form")
                ok = false
                continue
            }
            ft, tok := resolve_type(c, f.type, .Field)
            if !tok {
                ok = false
            }
            for nm in f.names {
                id, is_id := nm.derived_expr.(^ast.Ident)
                if !is_id {
                    diag_node(c, .E_UNSUPPORTED_SYNTAX, nm, "unsupported field name")
                    ok = false
                    continue
                }
                fname := intern(c, id.name)
                dup := false
                for prev in fields {
                    if prev.name == fname {
                        dup = true
                    }
                }
                if dup {
                    diag_node(c, .E_DUPLICATE_DECL, nm, "duplicate field '%s'", fname)
                    ok = false
                    continue
                }
                append(&fields, Field_Decl{fname, ft, node_span(c, nm)})
            }
        }
    }
    if !ok {
        return false
    }
    append(&c.m.structs, Struct_Decl{e.name, node_span(c, e.vd), fields[:]})
    return true
}

Member_Ref_Scan :: struct {
    visitor: ast.Visitor,
    names:   map[string]struct{},
    found:   string,
}

member_ref_visit :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
    if node == nil {
        return nil
    }
    s := cast(^Member_Ref_Scan)v
    if id, ok := node.derived.(^ast.Ident); ok {
        if id.name in s.names && s.found == "" {
            s.found = id.name
        }
    }
    return v
}

// Name of the first member of `et` (declared anywhere in it) that `e` mentions.
enum_member_ref :: proc(et: ^ast.Enum_Type, e: ^ast.Expr) -> string {
    s: Member_Ref_Scan
    s.names = make(map[string]struct{}, context.temp_allocator)
    for me in et.fields {
        n := me
        if fv, is_fv := me.derived_expr.(^ast.Field_Value); is_fv {
            n = fv.field
        }
        if id, is_id := n.derived_expr.(^ast.Ident); is_id {
            s.names[id.name] = {}
        }
    }
    s.visitor = ast.Visitor{visit = member_ref_visit}
    ast.walk(&s.visitor, e)
    return s.found
}

lower_enum :: proc(c: ^Ctx, e: ^Entry) -> bool {
    et := ast.unparen_expr(e.vd.values[0]).derived_expr.(^ast.Enum_Type)
    if et.is_using {
        diag_node(c, .E_USING, et, "`using` enums are not supported")
        return false
    }
    if et.base_type == nil {
        diag_node(c, .E_ENUM_BACKING, et, "enum '%s' needs an explicit fixed-width backing type, e.g. `enum u8`", e.name)
        return false
    }
    bt, bok := resolve_type(c, et.base_type, .Local)
    if !bok {
        return false
    }
    if bt.kind != .Int {
        diag_node(c, .E_ENUM_BACKING, et.base_type, "enum backing type must be a fixed-width integer")
        return false
    }
    ok := true
    members: [dynamic]Enum_Member
    next := i128(0)
    for me in et.fields {
        name_expr := me
        value_expr: ^ast.Expr
        if fv, is_fv := me.derived_expr.(^ast.Field_Value); is_fv {
            name_expr = fv.field
            value_expr = fv.value
        }
        id, is_id := name_expr.derived_expr.(^ast.Ident)
        if !is_id {
            diag_node(c, .E_UNSUPPORTED_SYNTAX, me, "unsupported enum member")
            ok = false
            continue
        }
        if value_expr != nil {
            // Odin resolves a member name inside an enum initialiser to the
            // member, not to a package constant; the IR only knows the latter.
            if clash := enum_member_ref(et, value_expr); clash != "" {
                diag_node(c, .E_UNSUPPORTED_SYNTAX, value_expr,
                    "enum initialiser refers to member '%s' of its own enum; use a literal value", clash)
                ok = false
                continue
            }
            ve := lower_expr_const(c, value_expr)
            v, vok := const_int_value(c, ve)
            if !vok {
                ok = false
                continue
            }
            next = v
        }
        if !in_range(bt.int_kind, next) {
            diag_node(c, .E_CONST_RANGE, me, "enum value %v does not fit %s", next, int_name(bt.int_kind))
            ok = false
            next += 1
            continue
        }
        mname := intern(c, id.name)
        dup := false
        for prev in members {
            if prev.name == mname {
                diag_node(c, .E_DUPLICATE_DECL, me, "duplicate enum member '%s'", mname)
                dup = true
            } else if prev.value == next {
                diag_node(c, .E_ENUM_DUPLICATE, me, "enum member '%s' repeats the value %v of '%s'", mname, next, prev.name)
                dup = true
            }
            if dup {
                break
            }
        }
        if dup {
            ok = false
        } else {
            append(&members, Enum_Member{mname, next, node_span(c, me)})
        }
        next += 1
    }
    if !ok {
        return false
    }
    append(&c.m.enums, Enum_Decl{e.name, node_span(c, e.vd), bt.int_kind, members[:]})
    return true
}

// `NAME :: expr` or `NAME : T : expr`
lower_const :: proc(c: ^Ctx, e: ^Entry) -> bool {
    saved_fn, saved_const := c.fn, c.const_ctx
    c.fn = nil
    c.const_ctx = true
    defer {
        c.fn = saved_fn
        c.const_ctx = saved_const
    }
    decl_type := Type{}
    if e.vd.type != nil {
        t, tok := resolve_type(c, e.vd.type, .Local)
        if !tok {
            return false
        }
        if t.kind == .Struct {
            diag_node(c, .E_UNSUPPORTED_TYPE, e.vd.type, "struct constants are not supported")
            return false
        }
        decl_type = t
    }
    ex := lower_expr(c, e.vd.values[0], decl_type)
    if ex.type.kind == .Invalid {
        return false
    }
    if decl_type.kind != .Invalid {
        ex = coerce(c, ex, decl_type)
        if ex.type.kind == .Invalid {
            return false
        }
    }
    if ex.type.kind == .Struct {
        diag_node(c, .E_UNSUPPORTED_TYPE, e.vd.values[0], "struct constants are not supported")
        return false
    }
    v, vok := const_int_value(c, ex)
    if !vok {
        return false
    }
    e.type = ex.type
    e.cvalue = v
    append(&c.m.consts, Const_Decl{e.name, node_span(c, e.vd), ex.type, v})
    return true
}

// ---------------------------------------------------------------- procedures

resolve_signature :: proc(c: ^Ctx, e: ^Entry) {
    vd := e.vd
    pl := ast.unparen_expr(vd.values[0]).derived_expr.(^ast.Proc_Lit)
    pd := Proc_Decl{}
    pd.name = e.name
    pd.span = node_span(c, vd)
    pd.mode = c.m.default_mode
    if chk, has := e.checked.?; has {
        pd.mode = chk ? .Checked : .Wrap
    }
    ok := true

    if pl.body == nil {
        diag_node(c, .E_UNSUPPORTED_SYNTAX, pl, "procedure without a body")
        ok = false
    }
    pt := pl.type
    if pt.generic {
        at: ^ast.Node = pt
        if pt.params != nil {
            outer: for f in pt.params.list {
                for nm in f.names {
                    if _, is_poly := nm.derived_expr.(^ast.Poly_Type); is_poly {
                        at = nm
                        break outer
                    }
                }
                if f.type != nil {
                    if _, is_poly := f.type.derived_expr.(^ast.Poly_Type); is_poly {
                        at = f.type
                        break outer
                    }
                }
            }
        }
        diag_node(c, .E_POLYMORPHIC, at, "polymorphic procedures are not supported")
        ok = false
    }
    if cc, has_cc := pt.calling_convention.(string); has_cc && cc != "contextless" {
        diag_node(c, .E_UNSUPPORTED_SYNTAX, pt, "calling convention %s is not supported", cc)
        ok = false
    }
    if pl.tags != {} || pt.tags != {} || len(pl.where_clauses) > 0 || pt.diverging {
        diag_node(c, .E_UNSUPPORTED_SYNTAX, pt, "procedure tags, where clauses and #no_return are not supported")
        ok = false
    }

    state_found := false
    if ok && pt.params != nil {
        for f in pt.params.list {
            if f.flags != {} || f.default_value != nil || f.type == nil {
                diag_node(c, .E_UNSUPPORTED_SYNTAX, f, "parameter qualifiers, defaults and inferred types are not supported")
                ok = false
                continue
            }
            _, is_ptr := f.type.derived_expr.(^ast.Pointer_Type)
            for nm in f.names {
                id, is_id := nm.derived_expr.(^ast.Ident)
                if !is_id {
                    diag_node(c, .E_UNSUPPORTED_SYNTAX, nm, "unsupported parameter name")
                    ok = false
                    continue
                }
                pname := intern(c, id.name)
                if is_reserved_name(pname) {
                    diag_node(c, .E_DUPLICATE_DECL, nm, "'%s' redeclares a universe name or compiler temporary; the verified fragment does not model shadowing it", pname)
                    ok = false
                    continue
                }
                if is_ptr {
                    pointer := f.type.derived_expr.(^ast.Pointer_Type)
                    if state_found {
                        diag_node(c, .E_MULTI_POINTER, nm, "only one pointer parameter (the mutable state) is allowed")
                        ok = false
                        continue
                    }
                    if len(pd.locals) > 0 {
                        diag_node(c, .E_STATE_PARAM_POSITION, nm, "the ^State parameter must be the first parameter")
                        ok = false
                        continue
                    }
                    elem_t, eok := resolve_type(c, pointer.elem, .Local)
                    if !eok {
                        ok = false
                        continue
                    }
                    if elem_t.kind != .Struct {
                        diag_node(c, .E_RAW_POINTER, f.type, "the pointer parameter must point to a struct")
                        ok = false
                        continue
                    }
                    state_found = true
                    pd.kind = .State_Update
                    pd.state_type = elem_t.name
                    pd.state_name = pname
                    continue
                }
                pt_, tok := resolve_type(c, f.type, .Param)
                if !tok {
                    ok = false
                    continue
                }
                dup := false
                for l in pd.locals {
                    if l.name == pname && pname != "_" {
                        dup = true
                    }
                }
                if dup || (state_found && pname == pd.state_name) {
                    diag_node(c, .E_DUPLICATE_DECL, nm, "duplicate parameter '%s'", pname)
                    ok = false
                    continue
                }
                append(&pd.locals, Local{len(pd.locals), pname, pt_, true})
            }
        }
    }
    pd.param_count = len(pd.locals)

    if ok && pt.results != nil {
        rl := pt.results.list
        if len(rl) != 1 || len(rl[0].names) != 0 {
            diag_node(c, .E_UNSUPPORTED_SYNTAX, pt.results, "exactly one unnamed result is supported")
            ok = false
        } else {
            rt, rok := resolve_type(c, rl[0].type, .Result)
            if !rok {
                ok = false
            } else {
                pd.has_result = true
                pd.result = rt
            }
        }
    }

    pd.valid = ok
    e.failed = !ok
    e.proc_index = len(c.m.procs)
    append(&c.m.procs, pd)
}
