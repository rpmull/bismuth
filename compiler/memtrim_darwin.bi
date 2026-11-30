// memtrim elsewhere: the system allocator returns free memory itself.

fn release() { }

// BismuthAllocator.trim() (std after v0.1.1417) is not called yet: bic is
// bootstrapped from the previous release, whose std lacks it. A bic built
// with --allocator=bismuth trims its main heap from the free path instead.
// Call it here once the bootstrap starts from a release that has it.
