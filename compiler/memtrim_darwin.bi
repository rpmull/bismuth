// memtrim on macOS: the system allocator returns free memory itself; a bic
// built with --allocator=bismuth trims BismuthAllocator's heaps (trim does
// nothing in a bic that never allocated through it).

fn release() unsafe { BismuthAllocator.trim(); }
