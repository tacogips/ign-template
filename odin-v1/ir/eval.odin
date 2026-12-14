package ir

// Reference semantics of the IR: an executable big-step evaluator.
//
// This file *defines* what the IR means; the Quint and Lean extractors must
// agree with it, and ir_test.odin checks it against the native Odin compiler.
//
//   * Values are bool, integer (as an exact mathematical i128 that is always in
//     range of its type), enum (its numeric value) and struct (field values).
//   * `+ - *`   exact result; Wrap: reduce modulo 2^W into the type's range;
//               Checked: Fault.Overflow unless representable.
//   * unary `-` as `0 - x`, same modes; `~x` is the bitwise complement.
//   * `/ %`     truncating; Fault.Div_By_Zero when the divisor is 0 and (signed)
//               Fault.Div_Overflow for MIN / -1 and MIN % -1.
//   * `<< >>`   Fault.Shift_Range unless 0 <= count < width; `<<` drops the
//               bits shifted out, `>>` is arithmetic for signed types.
//   * `&& ||`   short circuit, so a guarded fault on the right is not reached.
//   * conversion between integer types (and enum -> integer) wraps.
//   * a State_Update procedure is the transformer
//         (State, args...) -> (State, result?) | Fault
//     `call_proc` commits the new state only when no Fault happened.

import "core:mem"

Value :: struct {
    kind:   Type_Kind,
    i:      i128, // Bool (0/1), Int, Enum
    fields: []Value, // Struct, in declaration order
}

Fault_Kind :: enum u8 {
    None,
    Div_By_Zero,
    Div_Overflow,
    Shift_Range,
    Overflow,
}

Fault :: struct {
    kind: Fault_Kind,
    span: Source_Span,
}

Interp :: struct {
    m:     ^Module,
    alloc: mem.Allocator,
}

Frame :: struct {
    p:      ^Proc_Decl,
    locals: []Value,
    state:  ^Value,
}

Flow :: enum u8 {
    Normal,
    Returned,
}

value_int :: proc(i: i128) -> Value {
    return Value{kind = .Int, i = i}
}

value_bool :: proc(b: bool) -> Value {
    return Value{kind = .Bool, i = b ? 1 : 0}
}

value_enum :: proc(i: i128) -> Value {
    return Value{kind = .Enum, i = i}
}

value_struct :: proc(fields: []Value, allocator := context.allocator) -> Value {
    f := make([]Value, len(fields), allocator)
    copy(f, fields)
    return Value{kind = .Struct, fields = f}
}

values_equal :: proc(a, b: Value) -> bool {
    if a.kind != b.kind || a.i != b.i || len(a.fields) != len(b.fields) {
        return false
    }
    for f, i in a.fields {
        if !values_equal(f, b.fields[i]) {
            return false
        }
    }
    return true
}

clone_value :: proc(v: Value, allocator: mem.Allocator) -> Value {
    if v.kind != .Struct {
        return v
    }
    out := Value{kind = .Struct, fields = make([]Value, len(v.fields), allocator)}
    for f, i in v.fields {
        out.fields[i] = clone_value(f, allocator)
    }
    return out
}

// Zero value of a type; the zero of an enum is the numeric value 0.
zero_value_of :: proc(m: ^Module, t: Type, allocator := context.allocator) -> Value {
    #partial switch t.kind {
    case .Struct:
        sd := find_struct(m, t.name)
        out := Value{kind = .Struct, fields = make([]Value, len(sd.fields), allocator)}
        for f, i in sd.fields {
            out.fields[i] = zero_value_of(m, f.type, allocator)
        }
        return out
    case .Bool, .Int, .Enum:
        return Value{kind = t.kind}
    }
    return {}
}

// ---------------------------------------------------------------- evaluation

@(private = "file")
fault_at :: proc(k: Fault_Kind, span: Source_Span) -> Fault {
    return Fault{k, span}
}

// u128 product of the magnitudes; both operands are at most 64 bits wide.
@(private = "file")
mul_exact :: proc(a, b: i128) -> (res: i128, huge: bool) {
    ua := u128(a) if a >= 0 else u128(-a)
    ub := u128(b) if b >= 0 else u128(-b)
    p := ua * ub
    if p > u128(1) << 100 {
        return 0, true
    }
    neg := (a < 0) != (b < 0)
    return -i128(p) if neg else i128(p), false
}

eval_const_expr :: proc(m: ^Module, e: ^Expr, allocator := context.allocator) -> (v: Value, f: Fault) {
    ev := Interp{m, allocator}
    return eval_expr(&ev, nil, e)
}

eval_expr :: proc(ev: ^Interp, fr: ^Frame, e: ^Expr) -> (v: Value, f: Fault) {
    switch n in e.node {
    case Int_Lit:
        return Value{kind = .Int, i = n.value}, {}
    case Bool_Lit:
        return value_bool(n.value), {}
    case Enum_Lit:
        return value_enum(n.value), {}
    case Const_Ref:
        k := e.type.kind
        if k == .Untyped_Int {
            k = .Int
        }
        return Value{kind = k, i = n.value}, {}
    case Local_Ref:
        return fr.locals[n.id], {}
    case State_Read:
        return fr.state^, {}
    case Field_Read:
        base: Value
        base, f = eval_expr(ev, fr, n.base)
        if f.kind != .None {
            return {}, f
        }
        sd := find_struct(ev.m, n.base.type.name)
        return base.fields[struct_field_index(sd, n.field)], {}
    case Unary:
        x: Value
        x, f = eval_expr(ev, fr, n.operand)
        if f.kind != .None {
            return {}, f
        }
        switch n.op {
        case .Neg:
            k := e.type.int_kind
            r := -x.i
            if n.mode == .Checked {
                if !in_range(k, r) {
                    return {}, fault_at(.Overflow, e.span)
                }
                return value_int(r), {}
            }
            return value_int(wrap_to(k, r)), {}
        case .Not:
            return value_bool(x.i == 0), {}
        case .Bit_Not:
            return value_int(wrap_to(e.type.int_kind, ~x.i)), {}
        }
    case Binary:
        return eval_binary(ev, fr, e, n)
    case Cast:
        x: Value
        x, f = eval_expr(ev, fr, n.operand)
        if f.kind != .None {
            return {}, f
        }
        return value_int(wrap_to(e.type.int_kind, x.i)), {}
    case Call:
        callee := find_proc(ev.m, n.callee)
        args := make([]Value, len(n.args), ev.alloc)
        for a, i in n.args {
            args[i], f = eval_expr(ev, fr, a)
            if f.kind != .None {
                return {}, f
            }
        }
        return exec_proc(ev, callee, nil, args)
    case Builtin_Call:
        vals: [3]i128
        for a, i in n.args {
            x: Value
            x, f = eval_expr(ev, fr, a)
            if f.kind != .None {
                return {}, f
            }
            vals[i] = x.i
        }
        switch n.builtin {
        case .Min:   return value_int(min(vals[0], vals[1])), {}
        case .Max:   return value_int(max(vals[0], vals[1])), {}
        case .Clamp: return value_int(min(max(vals[0], vals[1]), vals[2])), {}
        }
    case Struct_Lit:
        out := Value{kind = .Struct, fields = make([]Value, len(n.fields), ev.alloc)}
        for fi, i in n.fields {
            out.fields[i], f = eval_expr(ev, fr, fi.value)
            if f.kind != .None {
                return {}, f
            }
            out.fields[i] = clone_value(out.fields[i], ev.alloc)
        }
        return out, {}
    }
    return {}, {}
}

@(private = "file")
eval_binary :: proc(ev: ^Interp, fr: ^Frame, e: ^Expr, n: Binary) -> (v: Value, f: Fault) {
    l: Value
    l, f = eval_expr(ev, fr, n.left)
    if f.kind != .None {
        return {}, f
    }
    // short circuit
    if n.op == .And && l.i == 0 {
        return value_bool(false), {}
    }
    if n.op == .Or && l.i != 0 {
        return value_bool(true), {}
    }
    r: Value
    r, f = eval_expr(ev, fr, n.right)
    if f.kind != .None {
        return {}, f
    }
    a, b := l.i, r.i
    k := e.type.int_kind
    switch n.op {
    case .And, .Or:
        return value_bool(b != 0), {}
    case .Eq: return value_bool(a == b), {}
    case .Ne: return value_bool(a != b), {}
    case .Lt: return value_bool(a < b), {}
    case .Le: return value_bool(a <= b), {}
    case .Gt: return value_bool(a > b), {}
    case .Ge: return value_bool(a >= b), {}
    case .Add, .Sub:
        res := a + b if n.op == .Add else a - b
        if n.mode == .Checked {
            if !in_range(k, res) {
                return {}, fault_at(.Overflow, e.span)
            }
            return value_int(res), {}
        }
        return value_int(wrap_to(k, res)), {}
    case .Mul:
        if n.mode == .Checked {
            res, huge := mul_exact(a, b)
            if huge || !in_range(k, res) {
                return {}, fault_at(.Overflow, e.span)
            }
            return value_int(res), {}
        }
        return value_int(wrap_to(k, a * b)), {} // i128 multiplication wraps; the low bits are exact
    case .Div, .Rem:
        if b == 0 {
            return {}, fault_at(.Div_By_Zero, e.span)
        }
        if int_signed(k) && a == int_min(k) && b == -1 {
            return {}, fault_at(.Div_Overflow, e.span)
        }
        if n.op == .Div {
            return value_int(a / b), {}
        }
        return value_int(a % b), {}
    case .Bit_And:     return value_int(wrap_to(k, a & b)), {}
    case .Bit_Or:      return value_int(wrap_to(k, a | b)), {}
    case .Bit_Xor:     return value_int(wrap_to(k, a ~ b)), {}
    case .Bit_And_Not: return value_int(wrap_to(k, a &~ b)), {}
    case .Shl, .Shr:
        if b < 0 || b >= i128(int_bits(k)) {
            return {}, fault_at(.Shift_Range, e.span)
        }
        if n.op == .Shl {
            return value_int(wrap_to(k, a << u32(b))), {}
        }
        return value_int(a >> u32(b)), {}
    }
    return {}, {}
}

@(private = "file")
exec_proc :: proc(ev: ^Interp, pd: ^Proc_Decl, state: ^Value, args: []Value) -> (ret: Value, f: Fault) {
    fr := Frame{p = pd, state = state}
    fr.locals = make([]Value, len(pd.locals), ev.alloc)
    for i in 0 ..< pd.param_count {
        fr.locals[i] = clone_value(args[i], ev.alloc)
    }
    _, ret, f = exec_stmts(ev, &fr, pd.body)
    return
}

@(private = "file")
exec_stmts :: proc(ev: ^Interp, fr: ^Frame, stmts: []^Stmt) -> (flow: Flow, ret: Value, f: Fault) {
    for s in stmts {
        flow, ret, f = exec_stmt(ev, fr, s)
        if f.kind != .None || flow == .Returned {
            return
        }
    }
    return .Normal, {}, {}
}

@(private = "file")
exec_stmt :: proc(ev: ^Interp, fr: ^Frame, s: ^Stmt) -> (flow: Flow, ret: Value, f: Fault) {
    switch n in s.node {
    case Local_Decl:
        v: Value
        v, f = eval_expr(ev, fr, n.init)
        if f.kind != .None {
            return
        }
        fr.locals[n.local] = clone_value(v, ev.alloc)
    case Assign:
        v: Value
        v, f = eval_expr(ev, fr, n.value)
        if f.kind != .None {
            return
        }
        set_place(ev, fr, n.target, clone_value(v, ev.alloc))
    case If_Stmt:
        c: Value
        c, f = eval_expr(ev, fr, n.cond)
        if f.kind != .None {
            return
        }
        if c.i != 0 {
            return exec_stmts(ev, fr, n.then_body)
        }
        return exec_stmts(ev, fr, n.else_body)
    case Switch_Stmt:
        subj: Value
        subj, f = eval_expr(ev, fr, n.subject)
        if f.kind != .None {
            return
        }
        chosen := -1
        for sc, i in n.cases {
            for val in sc.values {
                if val == subj.i {
                    chosen = i
                }
            }
        }
        if chosen < 0 {
            for sc, i in n.cases {
                if sc.is_default {
                    chosen = i
                }
            }
        }
        if chosen >= 0 {
            return exec_stmts(ev, fr, n.cases[chosen].body)
        }
    case Return_Stmt:
        if n.value != nil {
            ret, f = eval_expr(ev, fr, n.value)
            if f.kind != .None {
                return
            }
            ret = clone_value(ret, ev.alloc)
        }
        return .Returned, ret, {}
    case Update_Call:
        callee := find_proc(ev.m, n.callee)
        args := make([]Value, len(n.args), ev.alloc)
        for a, i in n.args {
            args[i], f = eval_expr(ev, fr, a)
            if f.kind != .None {
                return
            }
        }
        r: Value
        r, f = exec_proc(ev, callee, fr.state, args)
        if f.kind != .None {
            return
        }
        if n.dest >= 0 {
            fr.locals[n.dest] = r
        }
    case Block:
        return exec_stmts(ev, fr, n.body)
    }
    return .Normal, {}, {}
}

@(private = "file")
set_place :: proc(ev: ^Interp, fr: ^Frame, p: Place, v: Value) {
    target: ^Value
    t: Type
    switch p.root {
    case .Local:
        target = &fr.locals[p.local]
        t = fr.p.locals[p.local].type
    case .State:
        target = fr.state
        t = Type{kind = .Struct, name = fr.p.state_type}
    }
    for fname in p.path {
        sd := find_struct(ev.m, t.name)
        idx := struct_field_index(sd, fname)
        target = &target.fields[idx]
        t = sd.fields[idx].type
    }
    target^ = v
}

// Run procedure `name`. For a State_Update procedure `state` is read and, only
// when the call does not fault, replaced by the new state. Results and the new
// state are allocated from `allocator`.
call_proc :: proc(m: ^Module, name: string, state: ^Value, args: []Value, allocator := context.allocator) -> (ret: Value, f: Fault, ok: bool) {
    if !module_ok(m) {
        return {}, {}, false
    }
    pd := find_proc(m, name)
    if pd == nil || len(args) != pd.param_count || (pd.kind == .State_Update) != (state != nil) {
        return {}, {}, false
    }
    ev := Interp{m, allocator}
    if pd.kind == .State_Update {
        work := clone_value(state^, allocator)
        ret, f = exec_proc(&ev, pd, &work, args)
        if f.kind == .None {
            state^ = work
        }
        return ret, f, true
    }
    ret, f = exec_proc(&ev, pd, nil, args)
    return ret, f, true
}
