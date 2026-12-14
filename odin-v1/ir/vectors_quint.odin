package ir

// Differential vectors for the Quint extraction.
//
// For every procedure of a module this generates inputs (type extrema first,
// then pseudo-random values), runs the reference evaluator (eval.odin, itself
// checked against native Odin in ir_test.odin) and writes each outcome as a
// Quint `run` test over the extracted definitions: either the exact result
// record or `.fault == true`. `quint test` then compares real Quint
// evaluation of the extracted code with the IR semantics.

import "core:fmt"
import "core:mem"
import "core:strings"

@(private = "file")
VECTORS_PER_RUN :: 8

// (shared with vectors_lean.odin)
Vec_Rng :: struct {
    s: u64,
}

vec_rng_next :: proc(r: ^Vec_Rng) -> u64 {
    // xorshift64*
    r.s ~= r.s >> 12
    r.s ~= r.s << 25
    r.s ~= r.s >> 27
    return r.s * 0x2545F4914F6CDD1D
}

@(private = "file")
edge_pool :: proc(k: Int_Kind) -> []i128 {
    lo, hi := int_min(k), int_max(k)
    cands := []i128{lo, lo + 1, -1, 0, 1, 2, 3, hi / 2, hi - 1, hi, 100, 255, 256, 65535, 65536}
    out := make([dynamic]i128, context.allocator)
    for c in cands {
        if c < lo || c > hi {
            continue
        }
        dup := false
        for o in out {
            if o == c {
                dup = true
            }
        }
        if !dup {
            append(&out, c)
        }
    }
    return out[:]
}

gen_value :: proc(m: ^Module, t: Type, r: ^Vec_Rng, diag_idx: int, salt: int) -> Value {
    switch t.kind {
    case .Bool:
        return value_bool((vec_rng_next(r) & 1) == 1)
    case .Int:
        pool := edge_pool(t.int_kind)
        if diag_idx < len(pool) * 2 {
            return value_int(pool[(diag_idx + salt) % len(pool)])
        }
        if vec_rng_next(r) % 5 < 2 {
            return value_int(pool[vec_rng_next(r) % u64(len(pool))])
        }
        return value_int(wrap_to(t.int_kind, i128(vec_rng_next(r)) | (i128(vec_rng_next(r)) << 64)))
    case .Enum:
        ed := find_enum(m, t.name)
        return value_enum(ed.members[(diag_idx + salt + int(vec_rng_next(r) % 3)) % len(ed.members)].value)
    case .Struct:
        sd := find_struct(m, t.name)
        fields := make([]Value, len(sd.fields), context.allocator)
        for f, i in sd.fields {
            fields[i] = gen_value(m, f.type, r, diag_idx, salt + i * 7 + 1)
        }
        return Value{kind = .Struct, fields = fields}
    case .Invalid, .Untyped_Int:
    }
    return {}
}

@(private = "file")
q_value :: proc(sb: ^strings.Builder, m: ^Module, t: Type, v: Value) {
    switch t.kind {
    case .Bool:
        strings.write_string(sb, "true" if v.i != 0 else "false")
    case .Int:
        strings.write_string(sb, quint_literal(v.i))
    case .Enum:
        ed := find_enum(m, t.name)
        for mem in ed.members {
            if mem.value == v.i {
                fmt.sbprintf(sb, "%s_%s", quint_type_name(t.name), mem.name)
                return
            }
        }
        strings.write_string(sb, "0")
    case .Struct:
        sd := find_struct(m, t.name)
        strings.write_string(sb, "{ ")
        for f, i in sd.fields {
            if i > 0 {
                strings.write_string(sb, ", ")
            }
            fmt.sbprintf(sb, "%s: ", quint_val_name(f.name))
            q_value(sb, m, f.type, v.fields[i])
        }
        strings.write_string(sb, " }")
    case .Invalid, .Untyped_Int:
    }
}

// Quint text with `count` vectors per procedure, or ok = false when the module
// does not load cleanly.
quint_vectors :: proc(m: ^Module, module_name: string, seed: u64, count: int, allocator := context.allocator) -> (text: string, ok: bool) {
    if !module_ok(m) || count < 1 || quint_module_name_problem(module_name) != "" {
        return "", false
    }
    // everything but the result lives in a scratch arena
    scratch: mem.Dynamic_Arena
    mem.dynamic_arena_init(&scratch, allocator, allocator)
    defer mem.dynamic_arena_destroy(&scratch)
    context.allocator = mem.dynamic_arena_allocator(&scratch)
    sb: strings.Builder
    fmt.sbprintf(&sb, "// raven-ir quint-vectors: expected values computed by the IR reference evaluator\n")
    fmt.sbprintf(&sb, "// seed %d, %d vectors per procedure\n", seed, count)
    fmt.sbprintf(&sb, "module %s_vectors {{\n", module_name)
    fmt.sbprintf(&sb, "  import %s.* from \"./%s\"\n", module_name, module_name)
    faults := 0
    total := 0
    for &p in m.procs {
        r := Vec_Rng{seed * 0x9E3779B97F4A7C15 + u64(len(p.name)) * 2654435761 + 1}
        for _ in 0 ..< 4 {
            vec_rng_next(&r)
        }
        conds := make([dynamic]string, context.allocator)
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
            parameterless := sp == nil && p.param_count == 0 // defined as a value, called without parentheses
            fmt.sbprintf(&call, "%s%s", quint_val_name(p.name), "" if parameterless else "(")
            n := 0
            if sp != nil {
                q_value(&call, m, Type{kind = .Struct, name = p.state_type}, before)
                n += 1
            }
            for j in 0 ..< p.param_count {
                if n > 0 {
                    strings.write_string(&call, ", ")
                }
                q_value(&call, m, p.locals[j].type, args[j])
                n += 1
            }
            if !parameterless {
                strings.write_string(&call, ")")
            }
            total += 1
            if f.kind != .None {
                faults += 1
                append(&conds, fmt.aprintf("%s.fault == true", strings.to_string(call), allocator = context.allocator))
                continue
            }
            res := strings.Builder{}
            strings.write_string(&res, "{ ")
            if p.kind == .State_Update {
                strings.write_string(&res, "st: ")
                q_value(&res, m, Type{kind = .Struct, name = p.state_type}, state)
                strings.write_string(&res, ", ")
            }
            if p.has_result {
                strings.write_string(&res, "ret: ")
                q_value(&res, m, p.result, ret)
                strings.write_string(&res, ", ")
            }
            strings.write_string(&res, "fault: false }")
            append(&conds, fmt.aprintf("%s == %s", strings.to_string(call), strings.to_string(res), allocator = context.allocator))
        }
        // `quint test` pays a start-up cost per run, so vectors are grouped
        for start := 0; start < len(conds); start += VECTORS_PER_RUN {
            stop := min(start + VECTORS_PER_RUN, len(conds))
            fmt.sbprintf(&sb, "  // %s: vectors %d..%d\n", p.name, start, stop - 1)
            fmt.sbprintf(&sb, "  run vec_%s_%d = {{ assert(\n", p.name, start / VECTORS_PER_RUN)
            for c, k in conds[start:stop] {
                fmt.sbprintf(&sb, "    %s%s\n", "" if k == 0 else "and ", c)
            }
            fmt.sbprintf(&sb, "  ) }}\n")
        }
    }
    fmt.sbprintf(&sb, "  // %d vectors, %d expected faults\n}}\n", total, faults)
    return strings.clone(strings.to_string(sb), allocator), true
}
