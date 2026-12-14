package ir

// raven-ir: source-located, typed verification IR for a strict fragment of Odin.
//
// The IR is produced from real Odin source by `core:odin/parser` (see
// frontend.odin) and consumed by the evaluator (eval.odin), the JSON dump
// (json.odin) and, in later stages, the Quint and Lean extractors.
//
// Semantics in one paragraph (details in eval.odin):
//   * every value is a bool, a fixed-width integer, an enum or a value struct;
//   * integer + - * and unary - are two's complement `.Wrap` by default and
//     fault with `.Overflow` in `.Checked` mode;
//   * / and % fault on a zero divisor and (signed) on MIN / -1;
//   * << and >> fault unless 0 <= shift < width;
//   * a State_Update procedure is the pure transformer
//         (State, args...) -> (State, result?) | Fault
//     and a Fault leaves the caller's state untouched.

import "core:mem"

Source_Span :: struct {
    file:       string,
    start_line: int,
    start_col:  int,
    end_line:   int,
    end_col:    int,
}

Diag_Code :: enum u8 {
    E_IO,
    E_PARSE,
    E_IMPORT,
    E_FOREIGN,
    E_GLOBAL_VAR,
    E_CONTEXT,
    E_DEFER,
    E_USING,
    E_HEAP_ALLOC,
    E_LOOP,
    E_RECURSION,
    E_PLATFORM_INT,
    E_FLOAT,
    E_STRING,
    E_SLICE,
    E_DYN_ARRAY,
    E_MAP,
    E_ARRAY,
    E_RAW_POINTER,
    E_POINTER_FIELD,
    E_UNION,
    E_ANY,
    E_UNSUPPORTED_TYPE,
    E_MULTI_POINTER,
    E_ADDRESS_OF,
    E_STATE_ALIAS,
    E_STATE_ESCAPE,
    E_STATE_TWICE,
    E_STATE_PARAM_POSITION,
    E_STATE_CALL_POSITION,
    E_SWITCH_NON_EXHAUSTIVE,
    E_SWITCH_DUPLICATE,
    E_NOT_CONST,
    E_UNKNOWN_CALL,
    E_UNKNOWN_IDENT,
    E_UNKNOWN_TYPE,
    E_UNKNOWN_FIELD,
    E_INFERRED_INT,
    E_TYPE_MISMATCH,
    E_CONST_RANGE,
    E_CONST_CYCLE,
    E_ARITY,
    E_MISSING_RETURN,
    E_ENUM_BACKING,
    E_ENUM_ZERO,
    E_ENUM_DUPLICATE,
    E_STRUCT_CYCLE,
    E_DUPLICATE_DECL,
    E_POLYMORPHIC,
    E_PROC_VALUE,
    E_BRANCH,
    E_WHEN,
    E_ATTRIBUTE,
    E_UNSUPPORTED_SYNTAX,
    E_INTERNAL, // a violated IR invariant found by validate_module
    W_ALWAYS_FAULTS, // warning: a fault site whose literal operand makes it fault every time it is reached
}

Diagnostic :: struct {
    code:    Diag_Code,
    span:    Source_Span,
    message: string,
}

Int_Kind :: enum u8 {
    I8,
    I16,
    I32,
    I64,
    U8,
    U16,
    U32,
    U64,
}

int_bits :: proc(k: Int_Kind) -> int {
    switch k {
    case .I8, .U8:   return 8
    case .I16, .U16: return 16
    case .I32, .U32: return 32
    case .I64, .U64: return 64
    }
    return 0
}

int_signed :: proc(k: Int_Kind) -> bool {
    switch k {
    case .I8, .I16, .I32, .I64: return true
    case .U8, .U16, .U32, .U64: return false
    }
    return false
}

int_min :: proc(k: Int_Kind) -> i128 {
    if int_signed(k) {
        return -(i128(1) << u32(int_bits(k) - 1))
    }
    return 0
}

int_max :: proc(k: Int_Kind) -> i128 {
    if int_signed(k) {
        return (i128(1) << u32(int_bits(k) - 1)) - 1
    }
    return (i128(1) << u32(int_bits(k))) - 1
}

int_name :: proc(k: Int_Kind) -> string {
    switch k {
    case .I8:  return "i8"
    case .I16: return "i16"
    case .I32: return "i32"
    case .I64: return "i64"
    case .U8:  return "u8"
    case .U16: return "u16"
    case .U32: return "u32"
    case .U64: return "u64"
    }
    return "?"
}

int_kind_from_name :: proc(name: string) -> (k: Int_Kind, ok: bool) {
    switch name {
    case "i8":  return .I8, true
    case "i16": return .I16, true
    case "i32": return .I32, true
    case "i64": return .I64, true
    case "u8":  return .U8, true
    case "u16": return .U16, true
    case "u32": return .U32, true
    case "u64": return .U64, true
    }
    return .I8, false
}

// Wrap a mathematical integer into the two's complement range of k.
wrap_to :: proc(k: Int_Kind, v: i128) -> i128 {
    bits := u32(int_bits(k))
    mask := (i128(1) << bits) - 1
    r := v & mask
    if int_signed(k) && r >= (i128(1) << (bits - 1)) {
        r -= i128(1) << bits
    }
    return r
}

in_range :: proc(k: Int_Kind, v: i128) -> bool {
    return v >= int_min(k) && v <= int_max(k)
}

// Untyped_Int only exists inside the frontend; a finished module never has it.
Type_Kind :: enum u8 {
    Invalid,
    Bool,
    Int,
    Enum,
    Struct,
    Untyped_Int,
}

Type :: struct {
    kind:     Type_Kind,
    int_kind: Int_Kind, // Int
    name:     string,   // Enum, Struct
}

type_bool :: proc() -> Type {
    return Type{kind = .Bool}
}

type_int :: proc(k: Int_Kind) -> Type {
    return Type{kind = .Int, int_kind = k}
}

types_equal :: proc(a, b: Type) -> bool {
    if a.kind != b.kind {
        return false
    }
    #partial switch a.kind {
    case .Int:            return a.int_kind == b.int_kind
    case .Enum, .Struct:  return a.name == b.name
    }
    return true
}

type_string :: proc(t: Type) -> string {
    switch t.kind {
    case .Invalid:      return "<invalid>"
    case .Bool:         return "bool"
    case .Int:          return int_name(t.int_kind)
    case .Enum:         return t.name
    case .Struct:       return t.name
    case .Untyped_Int:  return "untyped integer"
    }
    return "?"
}

Overflow_Mode :: enum u8 {
    Wrap,
    Checked,
}

Guard :: enum u8 {
    Div_By_Zero, // divisor != 0
    Div_Overflow, // !(lhs == MIN && rhs == -1), signed only
    Shift_Range, // 0 <= shift < width
}

Guards :: bit_set[Guard;u8]

Unary_Op :: enum u8 {
    Neg,
    Not,
    Bit_Not,
}

Binary_Op :: enum u8 {
    Add,
    Sub,
    Mul,
    Div,
    Rem,
    Bit_And,
    Bit_Or,
    Bit_Xor,
    Bit_And_Not,
    Shl,
    Shr,
    Eq,
    Ne,
    Lt,
    Le,
    Gt,
    Ge,
    And,
    Or,
}

Builtin :: enum u8 {
    Min,
    Max,
    Clamp,
}

Expr :: struct {
    span: Source_Span,
    type: Type,
    node: Expr_Node,
}

Expr_Node :: union {
    Int_Lit,
    Bool_Lit,
    Enum_Lit,
    Const_Ref,
    Local_Ref,
    State_Read,
    Field_Read,
    Unary,
    Binary,
    Cast,
    Call,
    Builtin_Call,
    Struct_Lit,
}

Int_Lit :: struct {
    value: i128,
}

Bool_Lit :: struct {
    value: bool,
}

Enum_Lit :: struct {
    enum_name: string,
    member:    string,
    value:     i128,
}

Const_Ref :: struct {
    name:  string,
    value: i128, // already converted to the type of the enclosing Expr
}

Local_Ref :: struct {
    id:   int,
    name: string,
}

// The whole current value of the single mutable state (`s^`, or the base of `s.f`).
State_Read :: struct {}

Field_Read :: struct {
    base:  ^Expr,
    field: string,
}

Unary :: struct {
    op:      Unary_Op,
    operand: ^Expr,
    mode:    Overflow_Mode, // only meaningful for Neg
}

Binary :: struct {
    op:     Binary_Op,
    left:   ^Expr,
    right:  ^Expr,
    mode:   Overflow_Mode, // only meaningful for Add, Sub, Mul
    guards: Guards, // Div/Rem: div guards, Shl/Shr: shift guard
}

// Integer conversion with wrapping semantics; the target type is Expr.type.
Cast :: struct {
    operand: ^Expr,
}

Call :: struct {
    callee: string, // a Pure procedure of this module
    args:   []^Expr,
}

Builtin_Call :: struct {
    builtin: Builtin,
    args:    []^Expr,
}

Field_Init :: struct {
    name:  string,
    value: ^Expr,
}

// Always lists every field of the struct in declaration order.
Struct_Lit :: struct {
    fields: []Field_Init,
}

Stmt :: struct {
    span: Source_Span,
    node: Stmt_Node,
}

Stmt_Node :: union {
    Local_Decl,
    Assign,
    If_Stmt,
    Switch_Stmt,
    Return_Stmt,
    Update_Call,
    Block,
}

Local_Decl :: struct {
    local: int,
    init:  ^Expr,
}

Place_Root :: enum u8 {
    Local,
    State,
}

Place :: struct {
    root:  Place_Root,
    local: int, // Local root
    path:  []string, // field names; empty for the whole local / `s^`
    type:  Type,
}

Assign :: struct {
    target: Place,
    value:  ^Expr,
}

If_Stmt :: struct {
    cond:      ^Expr,
    then_body: []^Stmt,
    else_body: []^Stmt, // `else if` is a single nested If_Stmt
}

Switch_Case :: struct {
    span:       Source_Span,
    is_default: bool,
    values:     []i128,
    labels:     []string, // enum member names, parallel to values (empty for integer switches)
    body:       []^Stmt,
}

// Cases never fall through and never overlap; the switch is exhaustive
// (every enum member covered, or a default present). The frontend enforces it.
Switch_Stmt :: struct {
    subject: ^Expr,
    cases:   []Switch_Case,
}

Return_Stmt :: struct {
    value: ^Expr, // nil when the procedure has no result
}

// Call of a State_Update procedure on the current state. `dest` is the local
// receiving the result, or -1.
Update_Call :: struct {
    callee: string,
    args:   []^Expr, // value arguments only; the state is implicit
    dest:   int,
}

Block :: struct {
    body: []^Stmt,
}

Proc_Kind :: enum u8 {
    Pure,
    State_Update,
}

Local :: struct {
    id:       int,
    name:     string,
    type:     Type,
    is_param: bool,
}

Call_Site :: struct {
    callee: string,
    span:   Source_Span,
}

Proc_Decl :: struct {
    name:        string,
    span:        Source_Span,
    kind:        Proc_Kind,
    state_type:  string, // State_Update
    state_name:  string,
    mode:        Overflow_Mode,
    param_count: int, // locals[0:param_count] are the value parameters
    locals:      [dynamic]Local,
    has_result:  bool,
    result:      Type,
    body:        []^Stmt,
    callees:     [dynamic]Call_Site,
    valid:       bool, // false when the signature was rejected (body not lowered)
}

Field_Decl :: struct {
    name: string,
    type: Type,
    span: Source_Span,
}

Struct_Decl :: struct {
    name:   string,
    span:   Source_Span,
    fields: []Field_Decl,
}

Enum_Member :: struct {
    name:  string,
    value: i128,
    span:  Source_Span,
}

Enum_Decl :: struct {
    name:    string,
    span:    Source_Span,
    backing: Int_Kind,
    members: []Enum_Member,
}

// A named constant. `type.kind == .Untyped_Int` for untyped integer constants.
Const_Decl :: struct {
    name:  string,
    span:  Source_Span,
    type:  Type,
    value: i128,
}

File_Info :: struct {
    name:   string,
    sha256: string,
}

Module :: struct {
    package_name: string,
    files:        [dynamic]File_Info,
    structs:      [dynamic]Struct_Decl, // dependency order
    enums:        [dynamic]Enum_Decl,
    consts:       [dynamic]Const_Decl,
    procs:        [dynamic]Proc_Decl, // source order
    diags:        [dynamic]Diagnostic,
    default_mode: Overflow_Mode,
    arena:        mem.Dynamic_Arena,
    backing:      mem.Allocator,
    alloc:        mem.Allocator,
}

module_ok :: proc(m: ^Module) -> bool {
    return len(m.diags) == 0
}

destroy_module :: proc(m: ^Module) {
    if m == nil {
        return
    }
    backing := m.backing
    mem.dynamic_arena_destroy(&m.arena)
    free(m, backing)
}

find_struct :: proc(m: ^Module, name: string) -> ^Struct_Decl {
    for &s in m.structs {
        if s.name == name {
            return &s
        }
    }
    return nil
}

find_enum :: proc(m: ^Module, name: string) -> ^Enum_Decl {
    for &e in m.enums {
        if e.name == name {
            return &e
        }
    }
    return nil
}

find_proc :: proc(m: ^Module, name: string) -> ^Proc_Decl {
    for &p in m.procs {
        if p.name == name {
            return &p
        }
    }
    return nil
}

find_const :: proc(m: ^Module, name: string) -> ^Const_Decl {
    for &c in m.consts {
        if c.name == name {
            return &c
        }
    }
    return nil
}

struct_field_index :: proc(s: ^Struct_Decl, name: string) -> int {
    for f, i in s.fields {
        if f.name == name {
            return i
        }
    }
    return -1
}

// Number of integer widths and enum members etc. are not needed elsewhere;
// span formatting lives here so every consumer prints positions identically.
span_string :: proc(s: Source_Span, allocator := context.temp_allocator) -> string {
    return fmt_span(s, allocator)
}
