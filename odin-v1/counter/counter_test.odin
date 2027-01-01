#+test
package counter

import "core:testing"

@(test)
saturates_and_resets :: proc(t: ^testing.T) {
    state := State{value = 9}
    add(&state, 2)
    testing.expect_value(t, state.value, i64(10))
    reset(&state)
    testing.expect_value(t, state.value, i64(0))
}
