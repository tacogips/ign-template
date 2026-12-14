#include <lean/lean.h>

extern lean_object *RAVEN_MODULE(uint8_t);
extern void lean_initialize(void);
extern void lean_io_mark_end_initialization(void);

// Called once by the host's main thread before using any exports.
int raven_initialize(void) {
    lean_initialize();
    lean_object *result = RAVEN_MODULE(1);
    int ok = lean_io_result_is_ok(result);
    if (!ok) lean_io_result_show_error(result);
    lean_dec(result);
    if (ok) lean_io_mark_end_initialization();
    return ok;
}
