// memtrim on Linux: glibc keeps the memory a thread frees in that thread's
// arena, so bic's resident size only grows across phases that run on every
// core; release hands the arenas' free pages back to the system.

extern c fn malloc_trim(u64 pad) : i32;

fn release() unsafe { malloc_trim(0); }

// BismuthAllocator.trim() (std after v0.1.1417) is not called yet: bic is
// bootstrapped from the previous release, whose std lacks it. A bic built
// with --allocator=bismuth trims its main heap from the free path instead.
// Call it here once the bootstrap starts from a release that has it.
