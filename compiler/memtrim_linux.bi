// memtrim on Linux: glibc keeps the memory a thread frees in that thread's
// arena, so bic's resident size only grows across phases that run on every
// core; release hands the arenas' free pages back to the system.

extern c fn malloc_trim(u64 pad) : i32;

fn release() unsafe { malloc_trim(0); }
