// memtrim on Linux: glibc keeps the memory a thread frees in that thread's
// arena, so bic's resident size only grows across phases that run on every
// core; release hands the arenas' free pages back to the system. A bic
// built with --allocator=bismuth trims BismuthAllocator's heaps instead
// (trim does nothing in a bic that never allocated through it).

extern c fn malloc_trim(u64 pad) : i32;

fn release() unsafe {
    malloc_trim(0);
    BismuthAllocator.trim();
}
