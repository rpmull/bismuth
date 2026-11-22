// Division and remainder by constants (multiplies by magic numbers,
// with a pre-shift for even divisors) against the divide instruction
// for divisors that only show up at run time.
import std.os;

fn q64D3(u64 x) : u64 { x / 3 }
fn r64D3(u64 x) : u64 { x % 3 }
fn q64D6(u64 x) : u64 { x / 6 }
fn r64D6(u64 x) : u64 { x % 6 }
fn q64D7(u64 x) : u64 { x / 7 }
fn r64D7(u64 x) : u64 { x % 7 }
fn q64D10(u64 x) : u64 { x / 10 }
fn r64D10(u64 x) : u64 { x % 10 }
fn q64D12(u64 x) : u64 { x / 12 }
fn r64D12(u64 x) : u64 { x % 12 }
fn q64D24(u64 x) : u64 { x / 24 }
fn r64D24(u64 x) : u64 { x % 24 }
fn q64D25(u64 x) : u64 { x / 25 }
fn r64D25(u64 x) : u64 { x % 25 }
fn q64D60(u64 x) : u64 { x / 60 }
fn r64D60(u64 x) : u64 { x % 60 }
fn q64D100(u64 x) : u64 { x / 100 }
fn r64D100(u64 x) : u64 { x % 100 }
fn q64D125(u64 x) : u64 { x / 125 }
fn r64D125(u64 x) : u64 { x % 125 }
fn q64D641(u64 x) : u64 { x / 641 }
fn r64D641(u64 x) : u64 { x % 641 }
fn q64D1000(u64 x) : u64 { x / 1000 }
fn r64D1000(u64 x) : u64 { x % 1000 }
fn q64D10000(u64 x) : u64 { x / 10000 }
fn r64D10000(u64 x) : u64 { x % 10000 }
fn q64D1000000000(u64 x) : u64 { x / 1000000000 }
fn r64D1000000000(u64 x) : u64 { x % 1000000000 }
fn q64D1000000000000(u64 x) : u64 { x / 1000000000000 }
fn r64D1000000000000(u64 x) : u64 { x % 1000000000000 }
fn q64D1000000000000000000(u64 x) : u64 { x / 1000000000000000000 }
fn r64D1000000000000000000(u64 x) : u64 { x % 1000000000000000000 }
fn q64D4294967295(u64 x) : u64 { x / 4294967295 }
fn r64D4294967295(u64 x) : u64 { x % 4294967295 }
fn q64D4294967297(u64 x) : u64 { x / 4294967297 }
fn r64D4294967297(u64 x) : u64 { x % 4294967297 }
fn q64D3298534883328(u64 x) : u64 { x / 3298534883328 }
fn r64D3298534883328(u64 x) : u64 { x % 3298534883328 }
fn q64D9223372036854775807(u64 x) : u64 { x / 9223372036854775807 }
fn r64D9223372036854775807(u64 x) : u64 { x % 9223372036854775807 }
fn q64D9223372036854775809(u64 x) : u64 { x / 9223372036854775809 }
fn r64D9223372036854775809(u64 x) : u64 { x % 9223372036854775809 }
fn q64D18446744073709551615(u64 x) : u64 { x / 18446744073709551615 }
fn r64D18446744073709551615(u64 x) : u64 { x % 18446744073709551615 }
fn q64D18446744073709551613(u64 x) : u64 { x / 18446744073709551613 }
fn r64D18446744073709551613(u64 x) : u64 { x % 18446744073709551613 }
fn q64D6700417(u64 x) : u64 { x / 6700417 }
fn r64D6700417(u64 x) : u64 { x % 6700417 }
fn q64D274177(u64 x) : u64 { x / 274177 }
fn r64D274177(u64 x) : u64 { x % 274177 }
fn q32D3(u32 x) : u32 { x / 3 }
fn r32D3(u32 x) : u32 { x % 3 }
fn q32D6(u32 x) : u32 { x / 6 }
fn r32D6(u32 x) : u32 { x % 6 }
fn q32D7(u32 x) : u32 { x / 7 }
fn r32D7(u32 x) : u32 { x % 7 }
fn q32D10(u32 x) : u32 { x / 10 }
fn r32D10(u32 x) : u32 { x % 10 }
fn q32D12(u32 x) : u32 { x / 12 }
fn r32D12(u32 x) : u32 { x % 12 }
fn q32D24(u32 x) : u32 { x / 24 }
fn r32D24(u32 x) : u32 { x % 24 }
fn q32D25(u32 x) : u32 { x / 25 }
fn r32D25(u32 x) : u32 { x % 25 }
fn q32D60(u32 x) : u32 { x / 60 }
fn r32D60(u32 x) : u32 { x % 60 }
fn q32D100(u32 x) : u32 { x / 100 }
fn r32D100(u32 x) : u32 { x % 100 }
fn q32D125(u32 x) : u32 { x / 125 }
fn r32D125(u32 x) : u32 { x % 125 }
fn q32D641(u32 x) : u32 { x / 641 }
fn r32D641(u32 x) : u32 { x % 641 }
fn q32D1000(u32 x) : u32 { x / 1000 }
fn r32D1000(u32 x) : u32 { x % 1000 }
fn q32D10000(u32 x) : u32 { x / 10000 }
fn r32D10000(u32 x) : u32 { x % 10000 }
fn q32D1000000000(u32 x) : u32 { x / 1000000000 }
fn r32D1000000000(u32 x) : u32 { x % 1000000000 }
fn q32D4294967295(u32 x) : u32 { x / 4294967295 }
fn r32D4294967295(u32 x) : u32 { x % 4294967295 }
fn q32D6700417(u32 x) : u32 { x / 6700417 }
fn r32D6700417(u32 x) : u32 { x % 6700417 }
fn q32D274177(u32 x) : u32 { x / 274177 }
fn r32D274177(u32 x) : u32 { x % 274177 }

fn main() {
    // 1, but not a constant the optimizer can see
    let k = u64(os.args().len() > 99 ? 2 : 1);
    var bad = 0;
    var List<u64> xs = [0, 1, 2, 3, 99, 100, 101, 4294967295, 4294967296, 9223372036854775807, 9223372036854775808, 18446744073709551615, 18446744073709551614, 10000000000000000000];
    for i in 0..300 { ref xs.push(u64.wrap(i * 7919 + i * i * 104729) * u64.wrap(i + 1) * 2654435761); }
    var List<u32> ys = [0, 1, 2, 3, 99, 100, 2147483647, 2147483648, 4294967295, 4294967294, 4000000000];
    for x in xs { ref ys.push(u32.wrap(x)); }
    let dv3 = u64(3) * k;
    for x in xs { if q64D3(x) != x / dv3 || r64D3(x) != x % dv3 { bad += 1; print("u64 {x} / 3"); } }
    let dv6 = u64(6) * k;
    for x in xs { if q64D6(x) != x / dv6 || r64D6(x) != x % dv6 { bad += 1; print("u64 {x} / 6"); } }
    let dv7 = u64(7) * k;
    for x in xs { if q64D7(x) != x / dv7 || r64D7(x) != x % dv7 { bad += 1; print("u64 {x} / 7"); } }
    let dv10 = u64(10) * k;
    for x in xs { if q64D10(x) != x / dv10 || r64D10(x) != x % dv10 { bad += 1; print("u64 {x} / 10"); } }
    let dv12 = u64(12) * k;
    for x in xs { if q64D12(x) != x / dv12 || r64D12(x) != x % dv12 { bad += 1; print("u64 {x} / 12"); } }
    let dv24 = u64(24) * k;
    for x in xs { if q64D24(x) != x / dv24 || r64D24(x) != x % dv24 { bad += 1; print("u64 {x} / 24"); } }
    let dv25 = u64(25) * k;
    for x in xs { if q64D25(x) != x / dv25 || r64D25(x) != x % dv25 { bad += 1; print("u64 {x} / 25"); } }
    let dv60 = u64(60) * k;
    for x in xs { if q64D60(x) != x / dv60 || r64D60(x) != x % dv60 { bad += 1; print("u64 {x} / 60"); } }
    let dv100 = u64(100) * k;
    for x in xs { if q64D100(x) != x / dv100 || r64D100(x) != x % dv100 { bad += 1; print("u64 {x} / 100"); } }
    let dv125 = u64(125) * k;
    for x in xs { if q64D125(x) != x / dv125 || r64D125(x) != x % dv125 { bad += 1; print("u64 {x} / 125"); } }
    let dv641 = u64(641) * k;
    for x in xs { if q64D641(x) != x / dv641 || r64D641(x) != x % dv641 { bad += 1; print("u64 {x} / 641"); } }
    let dv1000 = u64(1000) * k;
    for x in xs { if q64D1000(x) != x / dv1000 || r64D1000(x) != x % dv1000 { bad += 1; print("u64 {x} / 1000"); } }
    let dv10000 = u64(10000) * k;
    for x in xs { if q64D10000(x) != x / dv10000 || r64D10000(x) != x % dv10000 { bad += 1; print("u64 {x} / 10000"); } }
    let dv1000000000 = u64(1000000000) * k;
    for x in xs { if q64D1000000000(x) != x / dv1000000000 || r64D1000000000(x) != x % dv1000000000 { bad += 1; print("u64 {x} / 1000000000"); } }
    let dv1000000000000 = u64(1000000000000) * k;
    for x in xs { if q64D1000000000000(x) != x / dv1000000000000 || r64D1000000000000(x) != x % dv1000000000000 { bad += 1; print("u64 {x} / 1000000000000"); } }
    let dv1000000000000000000 = u64(1000000000000000000) * k;
    for x in xs { if q64D1000000000000000000(x) != x / dv1000000000000000000 || r64D1000000000000000000(x) != x % dv1000000000000000000 { bad += 1; print("u64 {x} / 1000000000000000000"); } }
    let dv4294967295 = u64(4294967295) * k;
    for x in xs { if q64D4294967295(x) != x / dv4294967295 || r64D4294967295(x) != x % dv4294967295 { bad += 1; print("u64 {x} / 4294967295"); } }
    let dv4294967297 = u64(4294967297) * k;
    for x in xs { if q64D4294967297(x) != x / dv4294967297 || r64D4294967297(x) != x % dv4294967297 { bad += 1; print("u64 {x} / 4294967297"); } }
    let dv3298534883328 = u64(3298534883328) * k;
    for x in xs { if q64D3298534883328(x) != x / dv3298534883328 || r64D3298534883328(x) != x % dv3298534883328 { bad += 1; print("u64 {x} / 3298534883328"); } }
    let dv9223372036854775807 = u64(9223372036854775807) * k;
    for x in xs { if q64D9223372036854775807(x) != x / dv9223372036854775807 || r64D9223372036854775807(x) != x % dv9223372036854775807 { bad += 1; print("u64 {x} / 9223372036854775807"); } }
    let dv9223372036854775809 = u64(9223372036854775809) * k;
    for x in xs { if q64D9223372036854775809(x) != x / dv9223372036854775809 || r64D9223372036854775809(x) != x % dv9223372036854775809 { bad += 1; print("u64 {x} / 9223372036854775809"); } }
    let dv18446744073709551615 = u64(18446744073709551615) * k;
    for x in xs { if q64D18446744073709551615(x) != x / dv18446744073709551615 || r64D18446744073709551615(x) != x % dv18446744073709551615 { bad += 1; print("u64 {x} / 18446744073709551615"); } }
    let dv18446744073709551613 = u64(18446744073709551613) * k;
    for x in xs { if q64D18446744073709551613(x) != x / dv18446744073709551613 || r64D18446744073709551613(x) != x % dv18446744073709551613 { bad += 1; print("u64 {x} / 18446744073709551613"); } }
    let dv6700417 = u64(6700417) * k;
    for x in xs { if q64D6700417(x) != x / dv6700417 || r64D6700417(x) != x % dv6700417 { bad += 1; print("u64 {x} / 6700417"); } }
    let dv274177 = u64(274177) * k;
    for x in xs { if q64D274177(x) != x / dv274177 || r64D274177(x) != x % dv274177 { bad += 1; print("u64 {x} / 274177"); } }
    let dw3 = u32(3) * u32.wrap(k);
    for x in ys { if q32D3(x) != x / dw3 || r32D3(x) != x % dw3 { bad += 1; print("u32 {x} / 3"); } }
    let dw6 = u32(6) * u32.wrap(k);
    for x in ys { if q32D6(x) != x / dw6 || r32D6(x) != x % dw6 { bad += 1; print("u32 {x} / 6"); } }
    let dw7 = u32(7) * u32.wrap(k);
    for x in ys { if q32D7(x) != x / dw7 || r32D7(x) != x % dw7 { bad += 1; print("u32 {x} / 7"); } }
    let dw10 = u32(10) * u32.wrap(k);
    for x in ys { if q32D10(x) != x / dw10 || r32D10(x) != x % dw10 { bad += 1; print("u32 {x} / 10"); } }
    let dw12 = u32(12) * u32.wrap(k);
    for x in ys { if q32D12(x) != x / dw12 || r32D12(x) != x % dw12 { bad += 1; print("u32 {x} / 12"); } }
    let dw24 = u32(24) * u32.wrap(k);
    for x in ys { if q32D24(x) != x / dw24 || r32D24(x) != x % dw24 { bad += 1; print("u32 {x} / 24"); } }
    let dw25 = u32(25) * u32.wrap(k);
    for x in ys { if q32D25(x) != x / dw25 || r32D25(x) != x % dw25 { bad += 1; print("u32 {x} / 25"); } }
    let dw60 = u32(60) * u32.wrap(k);
    for x in ys { if q32D60(x) != x / dw60 || r32D60(x) != x % dw60 { bad += 1; print("u32 {x} / 60"); } }
    let dw100 = u32(100) * u32.wrap(k);
    for x in ys { if q32D100(x) != x / dw100 || r32D100(x) != x % dw100 { bad += 1; print("u32 {x} / 100"); } }
    let dw125 = u32(125) * u32.wrap(k);
    for x in ys { if q32D125(x) != x / dw125 || r32D125(x) != x % dw125 { bad += 1; print("u32 {x} / 125"); } }
    let dw641 = u32(641) * u32.wrap(k);
    for x in ys { if q32D641(x) != x / dw641 || r32D641(x) != x % dw641 { bad += 1; print("u32 {x} / 641"); } }
    let dw1000 = u32(1000) * u32.wrap(k);
    for x in ys { if q32D1000(x) != x / dw1000 || r32D1000(x) != x % dw1000 { bad += 1; print("u32 {x} / 1000"); } }
    let dw10000 = u32(10000) * u32.wrap(k);
    for x in ys { if q32D10000(x) != x / dw10000 || r32D10000(x) != x % dw10000 { bad += 1; print("u32 {x} / 10000"); } }
    let dw1000000000 = u32(1000000000) * u32.wrap(k);
    for x in ys { if q32D1000000000(x) != x / dw1000000000 || r32D1000000000(x) != x % dw1000000000 { bad += 1; print("u32 {x} / 1000000000"); } }
    let dw4294967295 = u32(4294967295) * u32.wrap(k);
    for x in ys { if q32D4294967295(x) != x / dw4294967295 || r32D4294967295(x) != x % dw4294967295 { bad += 1; print("u32 {x} / 4294967295"); } }
    let dw6700417 = u32(6700417) * u32.wrap(k);
    for x in ys { if q32D6700417(x) != x / dw6700417 || r32D6700417(x) != x % dw6700417 { bad += 1; print("u32 {x} / 6700417"); } }
    let dw274177 = u32(274177) * u32.wrap(k);
    for x in ys { if q32D274177(x) != x / dw274177 || r32D274177(x) != x % dw274177 { bad += 1; print("u32 {x} / 274177"); } }
    print("{bad} wrong, {q64D100(12345678901234567890)} {r64D100(12345678901234567890)} {q32D60(4000000000)} {r32D1000(4000000123)}");
}
