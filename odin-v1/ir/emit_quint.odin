package ir

// Quint backend: `ir.Module` -> executable Quint.
//
// Fidelity rules (the reference semantics is eval.odin):
//   * every integer is a Quint `int`; a value is always inside the range of its
//     Odin type. `.Wrap` operations reduce modulo 2^W (wrap_*), `.Checked`
//     operations, / % << >> turn a violated side condition into `fault`.
//   * a Pure procedure becomes   pure def f(args): { ret: R, fault: bool }
//     a State_Update procedure   pure def f(state_in: S, args): { st: S, ret: R, fault: bool }
//     Fields other than `fault` are meaningful only when `fault` is false; a
//     caller commits the new state only when no fault happened.
//   * the body is a chain of immutable "frames" { st, done, fault, ret, l<N>_<name> }.
//     `return` sets done, a fault sets done and fault, every statement after
//     that is skipped; branches rebuild the frame, so the text stays linear.
//   * enums are sum types with constructors <Type>_<Member>; structs are records.
//   * generated text is deterministic and carries the source SHA-256 and a hash
//     of its own body, so check_quint rejects stale and hand-edited files.

import "core:crypto/sha2"
import "core:encoding/hex"
import "core:fmt"
import "core:strings"

Quint_Options :: struct {
    module_name:  string, // Quint module name; defaults to the package name
    source_label: string, // path recorded in the header
}

QUINT_FORMAT :: "raven-ir/1 quint"

sha256_hex :: proc(s: string, allocator := context.allocator) -> string {
    sum: [sha2.DIGEST_SIZE_256]byte
    ctx: sha2.Context_256
    sha2.init_256(&ctx)
    sha2.update(&ctx, transmute([]byte)s)
    sha2.final(&ctx, sum[:])
    return string(hex.encode(sum[:], allocator))
}

@(private = "file")
Q :: struct {
    m:        ^Module,
    b:        strings.Builder, // body of the current definition
    indent:   int,
    diags:    [dynamic]Diagnostic,
    tmp:      int,
    // current procedure
    p:        ^Proc_Decl,
    frame:    string,
    may_done: bool, // the incoming frame may already be done
    exits:    bool, // the statement being translated may set done
    pnames:   map[int]string, // parameter local id -> Quint name
    // helper usage
    used_wrap: [Int_Kind]bool,
    used_in:   [Int_Kind]bool,
    used:      map[string]bool,
    used_enum: map[string]bool,
    taken:     map[string]string, // module level identifier -> what it names
    qproc:     map[string]string,
    qconst:    map[string]string,
    qtype:     map[string]string,
}

@(private = "file")
RESERVED :: []string{
    "module", "const", "var", "assume", "type", "val", "def", "pure", "action", "run", "temporal", "nondet", "import",
    "export", "from", "as", "if", "else", "all", "any", "and", "or", "iff", "implies", "match", "true", "false", "int",
    "str", "bool", "Int", "Nat", "Bool", "Set", "List", "Map", "Rec", "Tup", "always", "eventually", "next", "enabled",
    "assert", "not", "size", "length", "get", "set", "put", "keys", "values", "exists", "forall", "filter", "map", "fold",
    "foldl", "foldr", "head", "tail", "append", "concat", "range", "slice", "indices", "select", "replaceAt", "nth",
    "oneOf", "chooseSome", "powerset", "flatten", "union", "intersect", "exclude", "contains", "subseteq", "mapBy",
    "setBy", "setOfMaps", "to", "in", "reps", "then", "with", "fail", "unless", "orKeep", "weakFair", "strongFair",
    "q", "invariant", "observation", "leadsTo", "mustChange", "ite", "unionMatch", "ifElse", "state_in", "ret", "st",
    "done", "fault",
}

// Quint builtin operators that `quint typecheck` refuses to see redefined (QNT101),
// as definitions and as parameters. Each was confirmed against quint
// (impl-plans/fix-quint.md). A procedure or constant with such a name is rejected
// (a silent rename would leave the plain name bound to the builtin); a parameter is
// renamed, nobody calls a parameter by name.
@(private = "file")
BUILTIN_OPS :: []string{
    "eq", "neq", "item", "field", "fieldNames", "tuples", "isFinite", "getOnlyElement", "allLists", "allListsUpTo",
    "setToMap", "iadd", "isub", "iuminus", "imul", "idiv", "imod", "ipow", "ilt", "igt", "ilte", "igte", "assign",
    "expect", "actionAll", "actionAny", "variant", "matchVariant",
}

@(private = "file")
is_builtin_op :: proc(s: string) -> bool {
    for b in BUILTIN_OPS {
        if s == b {
            return true
        }
    }
    return false
}

// Words Quint rejects as a module name (probed with `quint typecheck`), plus the
// contextual keywords of the import syntax.
@(private = "file")
MODULE_KEYWORDS :: []string{
    "module", "const", "var", "assume", "type", "val", "def", "pure", "action", "run", "temporal", "nondet", "import",
    "export", "from", "as", "if", "else", "all", "any", "and", "or", "iff", "implies", "match", "true", "false", "int",
    "str", "bool",
}

// "" when `name` is usable as a Quint module name (and, with `_vectors` appended, as
// the vector module), otherwise the reason.
quint_module_name_problem :: proc(name: string) -> string {
    if name == "" {
        return "the module name is empty"
    }
    for ch, i in transmute([]u8)name {
        letter := (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || ch == '_'
        digit := ch >= '0' && ch <= '9'
        if !(letter || (digit && i > 0)) {
            return fmt.aprintf("the module name '%s' is not a Quint identifier ([A-Za-z_][A-Za-z0-9_]*)", name)
        }
    }
    if name == "_" {
        return "the module name '_' is not a Quint identifier"
    }
    for k in MODULE_KEYWORDS {
        if name == k {
            return fmt.aprintf("the module name '%s' is a Quint keyword; choose another with --module", name)
        }
    }
    return ""
}

// ASCII Odin identifier characters are the only ones copied into Quint.
@(private = "file")
ascii_ident :: proc(s: string) -> bool {
    for ch in transmute([]u8)s {
        if ch >= 0x80 {
            return false
        }
    }
    return true
}

@(private = "file")
HELPERS :: []string{
    "wrap_modulo", "div_trunc", "rem_trunc", "floor_div", "shift_amount", "shl_raw", "shr_raw", "bit_at", "bit_op",
    "bit_combine", "min_int", "max_int",
}

@(private = "file")
is_helper_name :: proc(s: string) -> bool {
    for h in HELPERS {
        if s == h {
            return true
        }
    }
    if strings.has_prefix(s, "wrap_") || strings.has_prefix(s, "in_") || strings.has_prefix(s, "enum_value_") {
        return true
    }
    return false
}

@(private = "file")
is_temp_name :: proc(s: string) -> bool {
    if len(s) < 2 || (s[0] != 't' && s[0] != 'f' && s[0] != 'e') {
        return false
    }
    for ch in transmute([]u8)s[1:] {
        if ch < '0' || ch > '9' {
            return false
        }
    }
    return true
}

@(private = "file")
is_reserved :: proc(s: string) -> bool {
    for r in RESERVED {
        if s == r {
            return true
        }
    }
    return false
}

// Value level identifier: lower-case words stay, collisions get the `u_` prefix.
@(private = "file")
qval :: proc(name: string) -> string {
    if is_reserved(name) || is_helper_name(name) || is_temp_name(name) || name[0] == '_' || name[0] == 'l' && is_local_name(name) {
        return strings.concatenate({"u_", name})
    }
    return name
}

// l<digits>_<rest> is reserved for frame fields.
@(private = "file")
is_local_name :: proc(s: string) -> bool {
    if len(s) < 3 || s[0] != 'l' {
        return false
    }
    i := 1
    for i < len(s) && s[i] >= '0' && s[i] <= '9' {
        i += 1
    }
    return i > 1 && i < len(s) && s[i] == '_'
}

@(private = "file")
qtype_name :: proc(name: string) -> string {
    first := name[0]
    if first < 'A' || first > 'Z' || is_reserved(name) {
        return strings.concatenate({"T_", name})
    }
    return name
}

@(private = "file")
literal :: proc(v: i128) -> string {
    if v < 0 {
        return fmt.aprintf("(-%d)", -v)
    }
    return fmt.aprintf("%d", v)
}

@(private = "file")
is_simple :: proc(s: string) -> bool {
    if s == "" {
        return false
    }
    if s[0] == '(' {
        // (-123)
        if len(s) < 4 || s[1] != '-' || s[len(s) - 1] != ')' {
            return false
        }
        for ch in transmute([]u8)s[2:len(s) - 1] {
            if ch < '0' || ch > '9' {
                return false
            }
        }
        return true
    }
    for ch in transmute([]u8)s {
        ok := (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9') || ch == '_' || ch == '.'
        if !ok {
            return false
        }
    }
    return true
}

@(private = "file")
q_diag :: proc(q: ^Q, code: Diag_Code, span: Source_Span, format: string, args: ..any) {
    append(&q.diags, Diagnostic{code, span, fmt.aprintf(format, ..args)})
}

@(private = "file")
w :: proc(q: ^Q, format: string, args: ..any) {
    for _ in 0 ..< q.indent {
        strings.write_string(&q.b, "  ")
    }
    fmt.sbprintf(&q.b, format, ..args)
    strings.write_byte(&q.b, '\n')
}

@(private = "file")
fresh :: proc(q: ^Q, prefix: string) -> string {
    q.tmp += 1
    return fmt.aprintf("%s%d", prefix, q.tmp)
}

@(private = "file")
use :: proc(q: ^Q, name: string) {
    q.used[name] = true
}

@(private = "file")
wrap_fn :: proc(q: ^Q, k: Int_Kind) -> string {
    q.used_wrap[k] = true
    use(q, "wrap_modulo")
    return fmt.aprintf("wrap_%s", int_name(k))
}

@(private = "file")
in_fn :: proc(q: ^Q, k: Int_Kind) -> string {
    q.used_in[k] = true
    return fmt.aprintf("in_%s", int_name(k))
}

@(private = "file")
enum_value_fn :: proc(q: ^Q, enum_name: string) -> string {
    q.used_enum[enum_name] = true
    return fmt.aprintf("enum_value_%s", q.qtype[enum_name])
}

@(private = "file")
qtype_of :: proc(q: ^Q, t: Type) -> string {
    #partial switch t.kind {
    case .Bool:         return "bool"
    case .Int:          return "int"
    case .Enum, .Struct: return q.qtype[t.name]
    }
    return "int"
}

@(private = "file")
ctor_name :: proc(q: ^Q, enum_name, member: string) -> string {
    return fmt.aprintf("%s_%s", q.qtype[enum_name], member)
}

@(private = "file")
enum_ctor_for_value :: proc(q: ^Q, t: Type, v: i128) -> (string, bool) {
    ed := find_enum(q.m, t.name)
    if ed == nil {
        return "", false
    }
    for mem in ed.members {
        if mem.value == v {
            return ctor_name(q, t.name, mem.name), true
        }
    }
    return "", false
}

@(private = "file")
zero_expr :: proc(q: ^Q, t: Type, span: Source_Span) -> string {
    #partial switch t.kind {
    case .Bool:
        return "false"
    case .Int:
        return "0"
    case .Enum:
        s, ok := enum_ctor_for_value(q, t, 0)
        if !ok {
            q_diag(q, .E_ENUM_ZERO, span, "enum %s has no member with value 0", t.name)
            return "0"
        }
        return s
    case .Struct:
        sd := find_struct(q.m, t.name)
        sb: strings.Builder
        strings.write_string(&sb, "{ ")
        for f, i in sd.fields {
            if i > 0 {
                strings.write_string(&sb, ", ")
            }
            fmt.sbprintf(&sb, "%s: %s", qval(f.name), zero_expr(q, f.type, span))
        }
        strings.write_string(&sb, " }")
        return strings.to_string(sb)
    }
    return "0"
}

// ---------------------------------------------------------------- expressions

@(private = "file")
Ev :: struct {
    v: string, // value expression
    f: string, // fault condition ("" when the expression cannot fault)
}

@(private = "file")
orf :: proc(a, b: string) -> string {
    if a == "" {
        return b
    }
    if b == "" {
        return a
    }
    return fmt.aprintf("%s or %s", a, b)
}

@(private = "file")
bind :: proc(q: ^Q, v: string) -> string {
    t := fresh(q, "t")
    w(q, "val %s = %s", t, v)
    return t
}

@(private = "file")
atom :: proc(q: ^Q, v: string) -> string {
    if is_simple(v) {
        return v
    }
    return bind(q, v)
}

@(private = "file")
bind_fault :: proc(q: ^Q, f: string) -> string {
    if f == "" || is_simple(f) || (strings.has_suffix(f, ".fault") && !strings.contains(f, " ")) {
        return f
    }
    t := fresh(q, "e")
    w(q, "val %s = %s", t, f)
    return t
}

@(private = "file")
literal_int :: proc(e: ^Expr) -> (i128, bool) {
    if n, ok := e.node.(Int_Lit); ok {
        return n.value, true
    }
    if n, ok := e.node.(Const_Ref); ok {
        return n.value, true
    }
    return 0, false
}

@(private = "file")
local_ref :: proc(q: ^Q, id: int) -> string {
    if name, ok := q.pnames[id]; ok {
        return name
    }
    return fmt.aprintf("%s.l%d_%s", q.frame, id, q.p.locals[id].name)
}

@(private = "file")
expr :: proc(q: ^Q, e: ^Expr) -> Ev {
    switch n in e.node {
    case Int_Lit:
        if e.type.kind == .Enum {
            if s, ok := enum_ctor_for_value(q, e.type, n.value); ok {
                return {s, ""}
            }
        }
        return {literal(n.value), ""}
    case Bool_Lit:
        return {"true" if n.value else "false", ""}
    case Enum_Lit:
        return {ctor_name(q, n.enum_name, n.member), ""}
    case Const_Ref:
        #partial switch e.type.kind {
        case .Bool:
            return {"true" if n.value != 0 else "false", ""}
        case .Enum:
            if s, ok := enum_ctor_for_value(q, e.type, n.value); ok {
                return {s, ""}
            }
        }
        if cd := find_const(q.m, n.name); cd != nil && cd.value == n.value {
            return {q.qconst[n.name], ""}
        }
        return {literal(n.value), ""}
    case Local_Ref:
        return {local_ref(q, n.id), ""}
    case State_Read:
        return {fmt.aprintf("%s.st", q.frame), ""}
    case Field_Read:
        base := expr(q, n.base)
        return {fmt.aprintf("%s.%s", atom(q, base.v), qval(n.field)), base.f}
    case Unary:
        x := expr(q, n.operand)
        return unary(q, e, n, x)
    case Binary:
        return binary(q, e, n)
    case Cast:
        x := expr(q, n.operand)
        src := n.operand.type
        #partial switch src.kind {
        case .Enum:
            return {fmt.aprintf("%s(%s)", wrap_fn(q, e.type.int_kind), fmt.aprintf("%s(%s)", enum_value_fn(q, src.name), x.v)), x.f}
        case .Bool:
            return {fmt.aprintf("(if (%s) 1 else 0)", x.v), x.f}
        case .Int:
            if int_min(e.type.int_kind) <= int_min(src.int_kind) && int_max(src.int_kind) <= int_max(e.type.int_kind) {
                return x
            }
        }
        return {fmt.aprintf("%s(%s)", wrap_fn(q, e.type.int_kind), x.v), x.f}
    case Call:
        args := make([dynamic]string)
        f := ""
        for a in n.args {
            r := expr(q, a)
            append(&args, r.v)
            f = orf(f, r.f)
        }
        call_text := q.qproc[n.callee]
        if len(args) > 0 {
            call_text = fmt.aprintf("%s(%s)", call_text, strings.join(args[:], ", "))
        }
        call := bind(q, call_text)
        return {fmt.aprintf("%s.ret", call), orf(f, fmt.aprintf("%s.fault", call))}
    case Builtin_Call:
        f := ""
        vs: [3]string
        for a, i in n.args {
            r := expr(q, a)
            vs[i] = r.v
            f = orf(f, r.f)
        }
        switch n.builtin {
        case .Min:
            use(q, "min_int")
            return {fmt.aprintf("min_int(%s, %s)", vs[0], vs[1]), f}
        case .Max:
            use(q, "max_int")
            return {fmt.aprintf("max_int(%s, %s)", vs[0], vs[1]), f}
        case .Clamp:
            use(q, "min_int")
            use(q, "max_int")
            return {fmt.aprintf("min_int(max_int(%s, %s), %s)", vs[0], vs[1], vs[2]), f}
        }
    case Struct_Lit:
        sb: strings.Builder
        strings.write_string(&sb, "{ ")
        f := ""
        for fi, i in n.fields {
            r := expr(q, fi.value)
            if i > 0 {
                strings.write_string(&sb, ", ")
            }
            fmt.sbprintf(&sb, "%s: %s", qval(fi.name), r.v)
            f = orf(f, r.f)
        }
        strings.write_string(&sb, " }")
        return {strings.to_string(sb), f}
    }
    return {"0", ""}
}

@(private = "file")
unary :: proc(q: ^Q, e: ^Expr, n: Unary, x: Ev) -> Ev {
    switch n.op {
    case .Not:
        return {fmt.aprintf("not(%s)", x.v), x.f}
    case .Bit_Not:
        return {fmt.aprintf("%s(-%s - 1)", wrap_fn(q, e.type.int_kind), atom(q, x.v)), x.f}
    case .Neg:
        k := e.type.int_kind
        raw := bind(q, fmt.aprintf("(0 - %s)", atom(q, x.v)))
        if n.mode == .Checked {
            f := bind_fault(q, orf(x.f, fmt.aprintf("not(%s(%s))", in_fn(q, k), raw)))
            return {raw, f}
        }
        return {fmt.aprintf("%s(%s)", wrap_fn(q, k), raw), x.f}
    }
    return x
}

@(private = "file")
binary :: proc(q: ^Q, e: ^Expr, n: Binary) -> Ev {
    l := expr(q, n.left)
    r := expr(q, n.right)
    k := e.type.int_kind
    f := orf(l.f, r.f)
    // Enum operands compare through their numeric value except for == and !=.
    ov :: proc(q: ^Q, x: ^Expr, v: string) -> string {
        if x.type.kind == .Enum {
            return fmt.aprintf("%s(%s)", enum_value_fn(q, x.type.name), v)
        }
        return v
    }
    switch n.op {
    case .And:
        // the right operand is only evaluated when the left one is true
        rf := ""
        if r.f != "" {
            rf = fmt.aprintf("(%s and %s)", l.v, r.f)
        }
        return {fmt.aprintf("(%s and %s)", l.v, r.v), bind_fault(q, orf(l.f, rf))}
    case .Or:
        rf := ""
        if r.f != "" {
            rf = fmt.aprintf("(not(%s) and %s)", l.v, r.f)
        }
        return {fmt.aprintf("(%s or %s)", l.v, r.v), bind_fault(q, orf(l.f, rf))}
    case .Eq: return {fmt.aprintf("(%s == %s)", l.v, r.v), f}
    case .Ne: return {fmt.aprintf("(%s != %s)", l.v, r.v), f}
    case .Lt: return {fmt.aprintf("(%s < %s)", ov(q, n.left, l.v), ov(q, n.right, r.v)), f}
    case .Le: return {fmt.aprintf("(%s <= %s)", ov(q, n.left, l.v), ov(q, n.right, r.v)), f}
    case .Gt: return {fmt.aprintf("(%s > %s)", ov(q, n.left, l.v), ov(q, n.right, r.v)), f}
    case .Ge: return {fmt.aprintf("(%s >= %s)", ov(q, n.left, l.v), ov(q, n.right, r.v)), f}
    case .Add, .Sub, .Mul:
        op := "+"
        if n.op == .Sub { op = "-" }
        if n.op == .Mul { op = "*" }
        raw := bind(q, fmt.aprintf("(%s %s %s)", l.v, op, r.v))
        if n.mode == .Checked {
            return {raw, bind_fault(q, orf(f, fmt.aprintf("not(%s(%s))", in_fn(q, k), raw)))}
        }
        return {fmt.aprintf("%s(%s)", wrap_fn(q, k), raw), f}
    case .Div, .Rem:
        a := atom(q, l.v)
        b := atom(q, r.v)
        zero_possible := true
        neg1_possible := int_signed(k)
        if c, ok := literal_int(n.right); ok {
            zero_possible = c == 0
            neg1_possible = neg1_possible && c == -1
        }
        if zero_possible {
            f = orf(f, fmt.aprintf("(%s == 0)", b))
        }
        if neg1_possible {
            f = orf(f, fmt.aprintf("(%s == %s and %s == -1)", a, literal(int_min(k)), b))
        }
        if n.op == .Div {
            use(q, "div_trunc")
            return {fmt.aprintf("div_trunc(%s, %s)", a, b), bind_fault(q, f)}
        }
        use(q, "rem_trunc")
        return {fmt.aprintf("rem_trunc(%s, %s)", a, b), bind_fault(q, f)}
    case .Bit_And, .Bit_Or, .Bit_Xor, .Bit_And_Not:
        use(q, "bit_combine")
        use(q, "bit_op")
        use(q, "bit_at")
        code := 0
        #partial switch n.op {
        case .Bit_Or:      code = 1
        case .Bit_Xor:     code = 2
        case .Bit_And_Not: code = 3
        }
        return {fmt.aprintf("%s(bit_combine(%d, %s, %s, %d))", wrap_fn(q, k), code, l.v, r.v, int_bits(k)), f}
    case .Shl, .Shr:
        a := atom(q, l.v)
        b := atom(q, r.v)
        f = bind_fault(q, orf(f, fmt.aprintf("(%s < 0 or %s >= %d)", b, b, int_bits(k))))
        if n.op == .Shl {
            use(q, "shl_raw")
            use(q, "shift_amount")
            return {fmt.aprintf("%s(shl_raw(%s, %s))", wrap_fn(q, k), a, b), f}
        }
        use(q, "shr_raw")
        use(q, "shift_amount")
        use(q, "floor_div")
        return {fmt.aprintf("shr_raw(%s, %s)", a, b), f}
    }
    return {"0", ""}
}

// ---------------------------------------------------------------- statements

@(private = "file")
fault_frame :: proc(frame: string) -> string {
    return fmt.aprintf("{{ ...%s, done: true, fault: true }}", frame)
}

// { ...base, a: { ...base.a, b: v } }
@(private = "file")
update_path :: proc(base: string, path: []string, v: string) -> string {
    if len(path) == 0 {
        return v
    }
    inner := update_path(fmt.aprintf("%s.%s", base, qval(path[0])), path[1:], v)
    return fmt.aprintf("{{ ...%s, %s: %s }}", base, qval(path[0]), inner)
}

@(private = "file")
stmts :: proc(q: ^Q, body: []^Stmt, fin: string) -> string {
    cur := fin
    for s in body {
        cur = stmt(q, s, cur)
    }
    return cur
}

@(private = "file")
stmt :: proc(q: ^Q, s: ^Stmt, fin: string) -> string {
    guard := q.may_done
    outer_exits := q.exits
    outer_may := q.may_done
    out := ""
    if guard {
        out = fresh(q, "f")
        w(q, "val %s = if (%s.done) %s else {{", out, fin, fin)
        q.indent += 1
    }
    q.may_done = false
    q.exits = false
    q.frame = fin
    inner := stmt_body(q, s, fin)
    inner_exits := q.exits
    if guard {
        w(q, "%s", inner)
        q.indent -= 1
        w(q, "}}")
    } else {
        out = inner
    }
    q.may_done = outer_may || inner_exits
    q.exits = outer_exits || inner_exits
    return out
}

@(private = "file")
stmt_body :: proc(q: ^Q, s: ^Stmt, fin: string) -> string {
    switch n in s.node {
    case Local_Decl:
        r := expr(q, n.init)
        out := fresh(q, "f")
        field := fmt.aprintf("l%d_%s", n.local, q.p.locals[n.local].name)
        if r.f != "" {
            q.exits = true
            w(q, "val %s = if (%s) %s else {{ ...%s, %s: %s }}", out, r.f, fault_frame(fin), fin, field, r.v)
        } else {
            w(q, "val %s = {{ ...%s, %s: %s }}", out, fin, field, r.v)
        }
        return out
    case Assign:
        r := expr(q, n.value)
        out := fresh(q, "f")
        base, root := "", ""
        if n.target.root == .State {
            base = fmt.aprintf("%s.st", fin)
            root = "st"
        } else {
            root = fmt.aprintf("l%d_%s", n.target.local, q.p.locals[n.target.local].name)
            base = fmt.aprintf("%s.%s", fin, root)
        }
        upd := update_path(base, n.target.path, r.v)
        if r.f != "" {
            q.exits = true
            w(q, "val %s = if (%s) %s else {{ ...%s, %s: %s }}", out, r.f, fault_frame(fin), fin, root, upd)
        } else {
            w(q, "val %s = {{ ...%s, %s: %s }}", out, fin, root, upd)
        }
        return out
    case If_Stmt:
        c := expr(q, n.cond)
        out := fresh(q, "f")
        head := ""
        if c.f != "" {
            q.exits = true
            head = fmt.aprintf("if (%s) %s else ", c.f, fault_frame(fin))
        }
        w(q, "val %s = %sif (%s) {{", out, head, c.v)
        q.indent += 1
        before := q.exits
        q.exits = false
        q.may_done = false
        t := stmts(q, n.then_body, fin)
        w(q, "%s", t)
        q.indent -= 1
        then_exits := q.exits
        w(q, "}} else {{")
        q.indent += 1
        q.exits = false
        q.may_done = false
        e := stmts(q, n.else_body, fin)
        w(q, "%s", e)
        q.indent -= 1
        w(q, "}}")
        q.exits = before || then_exits || q.exits
        return out
    case Switch_Stmt:
        sub := expr(q, n.subject)
        sv := atom(q, sub.v)
        if n.subject.type.kind == .Enum {
            sv = bind(q, fmt.aprintf("%s(%s)", enum_value_fn(q, n.subject.type.name), sv))
        }
        out := fresh(q, "f")
        head := ""
        if sub.f != "" {
            q.exits = true
            head = fmt.aprintf("if (%s) %s else ", sub.f, fault_frame(fin))
        }
        // cases never overlap; the default case, when present, is the final else
        cond_of :: proc(sc: Switch_Case, sv: string) -> string {
            sb: strings.Builder
            for v, i in sc.values {
                if i > 0 {
                    strings.write_string(&sb, " or ")
                }
                fmt.sbprintf(&sb, "%s == %s", sv, literal(v))
            }
            return strings.to_string(sb)
        }
        any_exits := q.exits
        lead := fmt.aprintf("val %s = %s", out, head)
        first := true
        default_idx := -1
        for sc, i in n.cases {
            if sc.is_default {
                default_idx = i
                continue
            }
            if len(sc.values) == 0 {
                continue
            }
            if first {
                w(q, "%sif (%s) {{", lead, cond_of(sc, sv))
            } else {
                w(q, "}} else if (%s) {{", cond_of(sc, sv))
            }
            first = false
            q.indent += 1
            q.exits = false
            q.may_done = false
            fb := stmts(q, sc.body, fin)
            w(q, "%s", fb)
            any_exits = any_exits || q.exits
            q.indent -= 1
        }
        if first {
            w(q, "%s{{", lead)
        } else {
            w(q, "}} else {{")
        }
        q.indent += 1
        q.exits = false
        q.may_done = false
        fb := fin
        if default_idx >= 0 {
            fb = stmts(q, n.cases[default_idx].body, fin)
        }
        w(q, "%s", fb)
        any_exits = any_exits || q.exits
        q.indent -= 1
        w(q, "}}")
        q.exits = any_exits
        return out
    case Return_Stmt:
        out := fresh(q, "f")
        q.exits = true
        if n.value == nil {
            w(q, "val %s = {{ ...%s, done: true }}", out, fin)
            return out
        }
        r := expr(q, n.value)
        if r.f != "" {
            w(q, "val %s = if (%s) %s else {{ ...%s, ret: %s, done: true }}", out, r.f, fault_frame(fin), fin, r.v)
        } else {
            w(q, "val %s = {{ ...%s, ret: %s, done: true }}", out, fin, r.v)
        }
        return out
    case Update_Call:
        callee := find_proc(q.m, n.callee)
        args := make([dynamic]string)
        append(&args, fmt.aprintf("%s.st", fin))
        f := ""
        for a in n.args {
            r := expr(q, a)
            append(&args, r.v)
            f = orf(f, r.f)
        }
        call := bind(q, fmt.aprintf("%s(%s)", q.qproc[n.callee], strings.join(args[:], ", ")))
        f = orf(f, fmt.aprintf("%s.fault", call))
        q.exits = true
        out := fresh(q, "f")
        dest := ""
        if n.dest >= 0 && callee.has_result {
            dest = fmt.aprintf(", l%d_%s: %s.ret", n.dest, q.p.locals[n.dest].name, call)
        }
        w(q, "val %s = if (%s) %s else {{ ...%s, st: %s.st%s }}", out, f, fault_frame(fin), fin, call, dest)
        return out
    case Block:
        return stmts(q, n.body, fin)
    }
    return fin
}

// ---------------------------------------------------------------- procedures

@(private = "file")
emit_proc :: proc(q: ^Q, p: ^Proc_Decl) {
    q.p = p
    q.tmp = 0
    q.pnames = make(map[int]string)
    q.may_done = false
    q.exits = false
    b: strings.Builder
    old := q.b
    q.b = b
    q.indent = 2

    params := make([dynamic]string)
    taken := make(map[string]bool)
    if p.kind == .State_Update {
        append(&params, fmt.aprintf("state_in: %s", q.qtype[p.state_type]))
    }
    for i in 0 ..< p.param_count {
        loc := p.locals[i]
        name := qval(loc.name)
        if name in q.taken || name in taken || name == "state_in" || is_builtin_op(name) {
            // a fresh name: neither a module level identifier nor another parameter
            name = strings.concatenate({"p_", loc.name})
            for (name in q.taken) || (name in taken) || name == "state_in" || is_reserved(name) || is_builtin_op(name) {
                name = strings.concatenate({"p_", name})
            }
        }
        taken[name] = true
        q.pnames[i] = name
        append(&params, fmt.aprintf("%s: %s", name, qtype_of(q, loc.type)))
    }

    // frame
    fields := make([dynamic]string)
    if p.kind == .State_Update {
        append(&fields, "st: state_in")
    }
    append(&fields, "done: false", "fault: false")
    if p.has_result {
        append(&fields, fmt.aprintf("ret: %s", zero_expr(q, p.result, p.span)))
    }
    for loc in p.locals[p.param_count:] {
        append(&fields, fmt.aprintf("l%d_%s: %s", loc.id, loc.name, zero_expr(q, loc.type, p.span)))
    }
    w(q, "val f0 = {{ %s }}", strings.join(fields[:], ", "))
    last := stmts(q, p.body, "f0")
    res := make([dynamic]string)
    if p.kind == .State_Update {
        // a faulted update commits nothing (ir/eval.odin call_proc): roll back to the input state
        append(&res, fmt.aprintf("st: if (%s.fault) state_in else %s.st", last, last))
    }
    if p.has_result {
        append(&res, fmt.aprintf("ret: %s.ret", last))
    }
    append(&res, fmt.aprintf("fault: %s.fault", last))
    w(q, "{{ %s }}", strings.join(res[:], ", "))
    body := strings.to_string(q.b)
    q.b = old
    q.indent = 1

    rtype := make([dynamic]string)
    if p.kind == .State_Update {
        append(&rtype, fmt.aprintf("st: %s", q.qtype[p.state_type]))
    }
    if p.has_result {
        append(&rtype, fmt.aprintf("ret: %s", qtype_of(q, p.result)))
    }
    append(&rtype, "fault: bool")
    w(q, "// %s:%d:%d", p.span.file, p.span.start_line, p.span.start_col)
    if p.mode == .Checked {
        w(q, "// overflow mode: checked (arithmetic that leaves the type range sets fault)")
    }
    if len(params) == 0 {
        // Quint reads `def f(): T` as a value, so a parameterless procedure is one
        w(q, "pure val %s: {{ %s }} = {{", q.qproc[p.name], strings.join(rtype[:], ", "))
    } else {
        w(q, "pure def %s(%s): {{ %s }} = {{", q.qproc[p.name], strings.join(params[:], ", "), strings.join(rtype[:], ", "))
    }
    strings.write_string(&q.b, body)
    w(q, "}}")
    w(q, "")
}

// Procedures in callee-first order (the call graph is acyclic).
@(private = "file")
order_procs :: proc(m: ^Module) -> []^Proc_Decl {
    out := make([dynamic]^Proc_Decl)
    seen := make(map[string]bool)
    visit :: proc(m: ^Module, p: ^Proc_Decl, seen: ^map[string]bool, out: ^[dynamic]^Proc_Decl) {
        if p.name in seen^ {
            return
        }
        seen^[p.name] = true
        for cs in p.callees {
            if c := find_proc(m, cs.callee); c != nil {
                visit(m, c, seen, out)
            }
        }
        append(out, p)
    }
    for &p in m.procs {
        visit(m, &p, &seen, &out)
    }
    return out[:]
}

@(private = "file")
claim :: proc(q: ^Q, name, what: string, span: Source_Span) {
    if prev, dup := q.taken[name]; dup {
        q_diag(q, .E_DUPLICATE_DECL, span, "the Quint name %s is produced by both %s and %s", name, prev, what)
        return
    }
    q.taken[name] = what
}

// ---------------------------------------------------------------- module

quint_header_prefix :: "// raven-ir extract-quint"

// Extract the module as Quint. On failure the diagnostics say why and the text is empty.
extract_quint :: proc(m: ^Module, opts: Quint_Options, allocator := context.allocator) -> (text: string, diags: []Diagnostic, ok: bool) {
    context.allocator = allocator
    if !module_ok(m) {
        return "", m.diags[:], false
    }
    q := new(Q)
    q.m = m
    q.used = make(map[string]bool)
    q.used_enum = make(map[string]bool)
    q.taken = make(map[string]string)
    q.qproc = make(map[string]string)
    q.qconst = make(map[string]string)
    q.qtype = make(map[string]string)

    module_name := opts.module_name if opts.module_name != "" else m.package_name
    if problem := quint_module_name_problem(module_name); problem != "" {
        q_diag(q, .E_UNSUPPORTED_SYNTAX, Source_Span{}, "%s", problem)
    }
    // Only ASCII identifiers are copied into Quint (its grammar has no Unicode letters).
    check_ascii :: proc(q: ^Q, name: string, span: Source_Span, what: string) {
        if !ascii_ident(name) {
            q_diag(q, .E_UNSUPPORTED_SYNTAX, span, "%s '%s' contains non-ASCII characters; Quint identifiers are ASCII only, rename it", what, name)
        }
    }
    for &e in m.enums {
        check_ascii(q, e.name, e.span, "enum")
        for mem in e.members {
            check_ascii(q, mem.name, mem.span, "enum member")
        }
    }
    for &s in m.structs {
        check_ascii(q, s.name, s.span, "struct")
        for f in s.fields {
            check_ascii(q, f.name, f.span, "field")
        }
    }
    for &c in m.consts {
        check_ascii(q, c.name, c.span, "constant")
    }
    for &p in m.procs {
        check_ascii(q, p.name, p.span, "procedure")
        for loc in p.locals {
            check_ascii(q, loc.name, p.span, "parameter or local variable")
        }
    }
    for h in HELPERS {
        q.taken[h] = "a Raven helper"
    }
    types_seen := make(map[string]string)
    for &e in m.enums {
        n := qtype_name(e.name)
        q.qtype[e.name] = n
        if prev, dup := types_seen[n]; dup {
            q_diag(q, .E_DUPLICATE_DECL, e.span, "Quint type %s is produced by both %s and %s", n, prev, e.name)
        } else {
            claim(q, n, fmt.aprintf("type %s", e.name), e.span)
        }
        types_seen[n] = e.name
    }
    for &s in m.structs {
        n := qtype_name(s.name)
        q.qtype[s.name] = n
        if prev, dup := types_seen[n]; dup {
            q_diag(q, .E_DUPLICATE_DECL, s.span, "Quint type %s is produced by both %s and %s", n, prev, s.name)
        } else {
            claim(q, n, fmt.aprintf("type %s", s.name), s.span)
        }
        types_seen[n] = s.name
        if len(s.fields) == 0 {
            q_diag(q, .E_UNSUPPORTED_TYPE, s.span, "struct %s has no fields; Quint has no empty record type", s.name)
        }
        fseen := make(map[string]bool)
        for f in s.fields {
            qf := qval(f.name)
            if qf in fseen {
                q_diag(q, .E_DUPLICATE_DECL, f.span, "field %s of %s collides with another field after renaming", f.name, s.name)
            }
            fseen[qf] = true
        }
    }
    for &e in m.enums {
        for mem in e.members {
            claim(q, ctor_name(q, e.name, mem.name), fmt.aprintf("enum member %s.%s", e.name, mem.name), mem.span)
        }
        claim(q, fmt.aprintf("enum_value_%s", q.qtype[e.name]), fmt.aprintf("the value function of %s", e.name), e.span)
    }
    for &c in m.consts {
        n := qval(c.name)
        if is_builtin_op(n) {
            q_diag(q, .E_UNSUPPORTED_SYNTAX, c.span, "constant '%s' is a Quint builtin operator and cannot be redefined (QNT101); rename it in Odin", c.name)
        }
        q.qconst[c.name] = n
        claim(q, n, fmt.aprintf("constant %s", c.name), c.span)
    }
    for &p in m.procs {
        n := qval(p.name)
        if is_builtin_op(n) {
            q_diag(q, .E_UNSUPPORTED_SYNTAX, p.span, "procedure '%s' is a Quint builtin operator and cannot be redefined (QNT101); rename it in Odin", p.name)
        }
        q.qproc[p.name] = n
        claim(q, n, fmt.aprintf("procedure %s", p.name), p.span)
    }
    if len(q.diags) > 0 {
        return "", q.diags[:], false
    }

    // ---- body (types, constants, procedures) then the helpers it needs
    types: strings.Builder
    q.b = types
    q.indent = 1
    for &e in m.enums {
        ctors := make([dynamic]string)
        for mem in e.members {
            append(&ctors, ctor_name(q, e.name, mem.name))
        }
        w(q, "// %s:%d:%d", e.span.file, e.span.start_line, e.span.start_col)
        // one member without a leading bar is read as a type alias (QNT404)
        bar := "| " if len(ctors) == 1 else ""
        w(q, "type %s = %s%s", q.qtype[e.name], bar, strings.join(ctors[:], " | "))
    }
    for &s in m.structs {
        fields := make([dynamic]string)
        for f in s.fields {
            append(&fields, fmt.aprintf("%s: %s", qval(f.name), qtype_of(q, f.type)))
        }
        w(q, "// %s:%d:%d", s.span.file, s.span.start_line, s.span.start_col)
        w(q, "type %s = {{ %s }}", q.qtype[s.name], strings.join(fields[:], ", "))
    }
    for &c in m.consts {
        #partial switch c.type.kind {
        case .Bool:
            w(q, "pure val %s = %s", q.qconst[c.name], "true" if c.value != 0 else "false")
        case .Enum:
        case:
            w(q, "pure val %s = %s", q.qconst[c.name], literal(c.value))
        }
    }
    w(q, "")
    type_text := strings.to_string(q.b)

    procs: strings.Builder
    q.b = procs
    for p in order_procs(m) {
        emit_proc(q, p)
    }
    proc_text := strings.to_string(q.b)
    if len(q.diags) > 0 {
        return "", q.diags[:], false
    }

    helpers: strings.Builder
    q.b = helpers
    q.indent = 1
    emit_helpers(q)
    helper_text := strings.to_string(q.b)

    body: strings.Builder
    fmt.sbprintf(&body, "module %s {{\n", module_name)
    strings.write_string(&body, helper_text)
    strings.write_string(&body, type_text)
    strings.write_string(&body, proc_text)
    strings.write_string(&body, "}\n")
    body_text := strings.to_string(body)

    hdr: strings.Builder
    fmt.sbprintf(&hdr, "%s (%s)\n", quint_header_prefix, QUINT_FORMAT)
    strings.write_string(&hdr, "// GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-quint`.\n")
    fmt.sbprintf(&hdr, "// source: %s\n", opts.source_label)
    for f in m.files {
        fmt.sbprintf(&hdr, "// source-file: %s sha256=%s\n", f.name, f.sha256)
    }
    fmt.sbprintf(&hdr, "// overflow-default: %s\n", "checked" if m.default_mode == .Checked else "wrap")
    fmt.sbprintf(&hdr, "// body-sha256: %s\n", sha256_hex(body_text))
    return strings.concatenate({strings.to_string(hdr), body_text}), nil, true
}

@(private = "file")
emit_helpers :: proc(q: ^Q) {
    any_used := false
    for k in Int_Kind {
        if q.used_wrap[k] || q.used_in[k] {
            any_used = true
        }
    }
    w(q, "// ---- fixed-width integer primitives (Quint `int` is unbounded) ----")
    if q.used["wrap_modulo"] {
        w(q, "pure def wrap_modulo(x: int, modulus: int): int = if (x %% modulus < 0) x %% modulus + modulus else x %% modulus")
    }
    for k in Int_Kind {
        name := int_name(k)
        modulus := i128(1) << u32(int_bits(k))
        if q.used_in[k] {
            w(q, "pure def in_%s(x: int): bool = x >= %s and x <= %s", name, literal(int_min(k)), literal(int_max(k)))
        }
        if q.used_wrap[k] {
            if int_signed(k) {
                half := modulus / 2
                w(q, "pure def wrap_%s(x: int): int = if (wrap_modulo(x, %d) >= %d) wrap_modulo(x, %d) - %d else wrap_modulo(x, %d)",
                    name, modulus, half, modulus, modulus, modulus)
            } else {
                w(q, "pure def wrap_%s(x: int): int = wrap_modulo(x, %d)", name, modulus)
            }
        }
    }
    _ = any_used
    if q.used["div_trunc"] {
        w(q, "pure def div_trunc(a: int, b: int): int = if (b == 0) 0 else a / b")
    }
    if q.used["rem_trunc"] {
        w(q, "pure def rem_trunc(a: int, b: int): int = if (b == 0) 0 else a %% b")
    }
    if q.used["floor_div"] {
        w(q, "pure def floor_div(a: int, b: int): int = if (a >= 0) a / b else -((-a + b - 1) / b)")
    }
    if q.used["shift_amount"] {
        w(q, "pure def shift_amount(n: int): int = if (n < 0 or n > 127) 0 else n")
    }
    if q.used["shl_raw"] {
        w(q, "pure def shl_raw(a: int, n: int): int = a * 2^shift_amount(n)")
    }
    if q.used["shr_raw"] {
        w(q, "pure def shr_raw(a: int, n: int): int = floor_div(a, 2^shift_amount(n))")
    }
    if q.used["bit_combine"] {
        w(q, "pure def bit_at(v: int, i: int): int = (v / 2^i) %% 2")
        w(q, "pure def bit_op(op: int, x: int, y: int): int = if (op == 0) x * y else if (op == 1) x + y - x * y else if (op == 2) (x + y) %% 2 else x * (1 - y)")
        w(q, "pure def bit_combine(op: int, a: int, b: int, bits: int): int = {{")
        w(q, "  val ua = wrap_modulo(a, 2^bits)")
        w(q, "  val ub = wrap_modulo(b, 2^bits)")
        w(q, "  0.to(bits - 1).fold(0, (acc, i) => acc + bit_op(op, bit_at(ua, i), bit_at(ub, i)) * 2^i)")
        w(q, "}}")
    }
    if q.used["min_int"] {
        w(q, "pure def min_int(a: int, b: int): int = if (a < b) a else b")
    }
    if q.used["max_int"] {
        w(q, "pure def max_int(a: int, b: int): int = if (a > b) a else b")
    }
    for &e in q.m.enums {
        if q.used_enum[e.name] {
            sb: strings.Builder
            for mem in e.members {
                fmt.sbprintf(&sb, " | %s => %s", ctor_name(q, e.name, mem.name), literal(mem.value))
            }
            w(q, "pure def enum_value_%s(x: %s): int = match x {{%s }}", q.qtype[e.name], q.qtype[e.name], strings.to_string(sb))
        }
    }
    w(q, "")
}

// ---------------------------------------------------------------- staleness check

Quint_Check :: enum u8 {
    Ok,
    Malformed, // not a raven-ir extraction at all
    Edited,    // the body no longer matches its recorded hash
    Stale,     // the body is intact but the source (or the extractor) changed
}

// Compare an existing extraction with a fresh one.
check_quint_text :: proc(existing, fresh_text: string) -> Quint_Check {
    return check_extraction_text(existing, fresh_text, quint_header_prefix, "//")
}

// Shared by the Quint and Lean backends: the header is the run of leading comment
// lines (`comment` is their marker), the body is the rest and must hash to the
// recorded `body-sha256`.
check_extraction_text :: proc(existing, fresh_text, header_prefix, comment: string) -> Quint_Check {
    if !strings.has_prefix(existing, header_prefix) {
        return .Malformed
    }
    // header = leading comment lines; body = the rest
    rest := existing
    body_hash := ""
    hash_key := strings.concatenate({comment, " body-sha256: "}, context.temp_allocator)
    for len(rest) > 0 && strings.has_prefix(rest, comment) {
        nl := strings.index_byte(rest, '\n')
        if nl < 0 {
            return .Malformed
        }
        line := rest[:nl]
        if strings.has_prefix(line, hash_key) {
            body_hash = line[len(hash_key):]
        }
        rest = rest[nl + 1:]
    }
    if body_hash == "" {
        return .Malformed
    }
    if sha256_hex(rest, context.temp_allocator) != body_hash {
        return .Edited
    }
    if existing != fresh_text {
        return .Stale
    }
    return .Ok
}

// Names as they appear in the extraction (shared with the vector generator).
quint_val_name :: proc(name: string) -> string {
    return qval(name)
}

quint_type_name :: proc(name: string) -> string {
    return qtype_name(name)
}

quint_literal :: proc(v: i128) -> string {
    return literal(v)
}
