package counter

State :: struct {
    value: i64,
}

add :: proc(s: ^State, amount: i64) {
    s.value = min(s.value + amount, 10)
}

reset :: proc(s: ^State) {
    s.value = 0
}
