package main

import "core:fmt"
import "core:os"
import lean "../lean-odin"

main :: proc() {
    if lean.raven_initialize() != 1 { os.exit(1) }
    for pos in ([]u32{0, 9, 10, 11, 0xffffffff}) {
        result := lean.raven_clamp(pos, 10)
        if result != min(pos, 10) { os.exit(1) }
        fmt.println(pos, "->", result)
    }
}
