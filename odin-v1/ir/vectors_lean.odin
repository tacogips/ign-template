package ir

// Differential vectors for the Lean extraction.
//
// Same inputs as the Quint vectors (type extrema first, then pseudo-random values).
// The expected outcome of every call comes from the IR reference evaluator
// (eval.odin, itself checked against native Odin in ir_test.odin). Each one is
// written as a Lean `#guard` over the extracted definitions: the extracted code is
// evaluated by real Lean and must produce exactly the evaluator's result, or
// `none` where the evaluator raises a Fault. A procedure that Lean cannot fault
// but the evaluator does is written as a guard that always fails.

import "core:fmt"
import "core:mem"
import "core:strings"

lean_val_name :: proc(name: string) -> string {
    return lval(name)
}

lean_type_name :: proc(name: string) -> string {
    return ltype_name(name)
}

@(private = "file")
lean_value :: proc(sb: ^strings.Builder, ns: string, m: ^Module, t: Type, v: Value) {
    switch t.kind {
    case .Bool:
        strings.write_string(sb, "true" if v.i != 0 else "false")
    case .Int:
        fmt.sbprintf(sb, "(%d : %s)", v.i, kind_type(t.int_kind))
    case .Enum:
        ed := find_enum(m, t.name)
        for mem in ed.members {
            if mem.value == v.i {
                fmt.sbprintf(sb, "%s.%s.%s", ns, ltype_name(t.name), lval(mem.name))
                return
            }
        }
        strings.write_string(sb, "(sorry : Nat)")
    case .Struct:
        sd := find_struct(m, t.name)
        strings.write_string(sb, "({ ")
        for f, i in sd.fields {
            if i > 0 {
                strings.write_string(sb, ", ")
            }
            fmt.sbprintf(sb, "%s := ", lval(f.name))
            lean_value(sb, ns, m, f.type, v.fields[i])
        }
        fmt.sbprintf(sb, " }} : %s.%s)", ns, ltype_name(t.name))
    case .Invalid, .Untyped_Int:
    }
}

// Lean text with `count` vectors per procedure, or ok = false when the module does not
// load cleanly or cannot be extracted. `import_name` is the Lean module of the extraction.
lean_vectors :: proc(m: ^Module, namespace, import_name: string, seed: u64, count: int, allocator := context.allocator) -> (text: string, ok: bool) {
    if !module_ok(m) || count < 1 {
        return "", false
    }
    scratch: mem.Dynamic_Arena
    mem.dynamic_arena_init(&scratch, allocator, allocator)
    defer mem.dynamic_arena_destroy(&scratch)
    context.allocator = mem.dynamic_arena_allocator(&scratch)
    faulty := make(map[string]bool)
    _, _, extracted := extract_lean(m, Lean_Options{module_name = namespace}, context.allocator, &faulty)
    if !extracted {
        return "", false
    }
    sb: strings.Builder
    fmt.sbprintf(&sb, "-- raven-ir lean-vectors: expected values computed by the IR reference evaluator\n")
    fmt.sbprintf(&sb, "-- seed %d, %d vectors per procedure\n", seed, count)
    fmt.sbprintf(&sb, "import %s\n\n", import_name)
    total := 0
    faults := 0
    for &p in m.procs {
        r := Vec_Rng{seed * 0x9E3779B97F4A7C15 + u64(len(p.name)) * 2654435761 + 1}
        for _ in 0 ..< 4 {
            vec_rng_next(&r)
        }
        fmt.sbprintf(&sb, "-- %s\n", p.name)
        for i in 0 ..< count {
            args := make([]Value, p.param_count, context.allocator)
            for j in 0 ..< p.param_count {
                args[j] = gen_value(m, p.locals[j].type, &r, i, j)
            }
            state: Value
            sp: ^Value
            if p.kind == .State_Update {
                state = gen_value(m, Type{kind = .Struct, name = p.state_type}, &r, i, 3)
                sp = &state
            }
            before: Value
            if sp != nil {
                before = clone_value(state, context.allocator)
            }
            ret, f, called := call_proc(m, p.name, sp, args, context.allocator)
            if !called {
                return "", false
            }
            call := strings.Builder{}
            fmt.sbprintf(&call, "(%s.%s", namespace, lval(p.name))
            if sp != nil {
                strings.write_string(&call, " ")
                lean_value(&call, namespace, m, Type{kind = .Struct, name = p.state_type}, before)
            }
            for j in 0 ..< p.param_count {
                strings.write_string(&call, " ")
                lean_value(&call, namespace, m, p.locals[j].type, args[j])
            }
            strings.write_string(&call, ")")
            total += 1
            is_option := faulty[p.name]
            if f.kind != .None {
                faults += 1
                if is_option {
                    fmt.sbprintf(&sb, "#guard %s.isNone\n", strings.to_string(call))
                } else {
                    fmt.sbprintf(&sb, "#guard false -- the evaluator faults (%v) but the extraction of %s cannot: %s\n",
                        f.kind, p.name, strings.to_string(call))
                }
                continue
            }
            res := strings.Builder{}
            if p.kind == .State_Update {
                if p.has_result {
                    strings.write_string(&res, "(")
                    lean_value(&res, namespace, m, Type{kind = .Struct, name = p.state_type}, state)
                    strings.write_string(&res, ", ")
                    lean_value(&res, namespace, m, p.result, ret)
                    strings.write_string(&res, ")")
                } else {
                    lean_value(&res, namespace, m, Type{kind = .Struct, name = p.state_type}, state)
                }
            } else if p.has_result {
                lean_value(&res, namespace, m, p.result, ret)
            } else {
                strings.write_string(&res, "()")
            }
            expect := strings.to_string(res)
            if is_option {
                expect = fmt.aprintf("some %s", expect)
            }
            fmt.sbprintf(&sb, "#guard decide (%s = %s)\n", strings.to_string(call), expect)
        }
    }
    fmt.sbprintf(&sb, "-- %d vectors, %d expected faults\n", total, faults)
    return strings.clone(strings.to_string(sb), allocator), true
}
