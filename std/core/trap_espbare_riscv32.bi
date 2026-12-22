// espDump tells what an exception was, and where.
fn espDump(u32 cause, *u32 regs) unsafe {
    if cause >> 31 != 0 {
        espSay("fatal: interrupt ");
        espHex(cause & 31);
        espSay(" has no handler");
    } else {
        espSay("fatal: ");
        espSay(match cause {
            0 => "jump to an address that is not even",
            1 => "no code to run at this address",
            2 => "illegal instruction",
            3 => "breakpoint",
            4 => "read from an address that is not aligned",
            5 => "read from an address without memory",
            6 => "write to an address that is not aligned",
            7 => "write to an address without memory",
            _ => "exception",
        });
    }
    espSay(", pc ");
    espHex(regs[0]);
    espSay(", address ");
    espHex(regs[32]);
    espStackEnd(regs[2]);
    espSay("\nregisters x0 (the pc) to x31:");
    espDumpRegs(regs, 32);
}

fn espEmulate(u32 cause, *u32 regs) : bool { false }
