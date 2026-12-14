// memtrim on OSMX: trim BismuthAllocator if active.

fn release() unsafe {
    BismuthAllocator.trim();
}
