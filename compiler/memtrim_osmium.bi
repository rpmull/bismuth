// memtrim on Osmium: trim BismuthAllocator if active.

fn release() unsafe {
    BismuthAllocator.trim();
}
