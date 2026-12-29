// Leak detection is disabled at build time for every ASan target (docs/rules/c.md).
extern "C" int __lsan_is_turned_off() { return 1; }
