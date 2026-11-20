// A month calendar, like cal(1): std.cli reads the flags, std.time does the
// dates. With no arguments it shows February and March 2024.
//
//   bic run calendar.bi
//   bic run calendar.bi --month 2026-11 -n 3 --sunday --weeks
//   bic run calendar.bi --help

import std.cli;
import std.os;
import std.time;

fn printMonth(view time.Date first, bool sunday, bool weeks) {
    let title = "{time.monthName(first.month)} {first.year}";
    let width = weeks ? 23 : 20;
    printRaw(" ".repeat((width - title.len()) / 2));
    print(title);
    if weeks { printRaw("Wk "); }
    print(sunday ? "Su Mo Tu We Th Fr Sa" : "Mo Tu We Th Fr Sa Su");
    // columns before the 1st: weekday numbers are ISO, Monday 1 to Sunday 7
    let wd = first.weekday().number();
    var col = sunday ? wd % 7 : wd - 1;
    var d = first.addDays(-col);
    let next = first.addMonths(1);
    while d < next {
        var line = StrBuf.new();
        if weeks {
            // the ISO week of the row's Thursday names the row
            let thursday = d.addDays(sunday ? 4 : 3);
            ref line.write(thursday.isoWeek().week < 10 ? " {thursday.isoWeek().week} " : "{thursday.isoWeek().week} ");
        }
        var i = 0;
        while i < 7 {
            if i > 0 { ref line.write(" "); }
            if d.month != first.month {
                ref line.write("  ");
            } else {
                ref line.write(d.day < 10 ? " {d.day}" : "{d.day}");
            }
            d = d.addDays(1);
            i += 1;
        }
        let row = ref line.take();
        print(row.trimEnd());
    }
}

fn main() {
    var app = cli.Command.new("calendar", "Prints months as a calendar.");
    ref app.strFlag("month", short: 'm', help: "the first month to show", def: "2024-02", valueName: "YYYY-MM");
    ref app.intFlag("count", short: 'n', help: "how many months", def: 2);
    ref app.boolFlag("sunday", short: 's', help: "start weeks on Sunday");
    ref app.boolFlag("weeks", short: 'w', help: "number the ISO weeks");
    let m = app.parseOs();

    let month = m.str("month");
    let start = time.Date.parse("{month}-01");
    if start.isErr() {
        eprint("calendar: --month wants YYYY-MM, not \"{month}\"");
        os.exit(2);
    }
    var first = start.or(time.Date { year: 1970 });
    var k = 0;
    while k < m.int("count") {
        if k > 0 { print(""); }
        printMonth(first, m.bool("sunday"), m.bool("weeks"));
        first = first.addMonths(1);
        k += 1;
    }
    let last = first.addDays(-1);
    print("\n{month} to {last}: {start.or(last).daysUntil(last) + 1} days");
}
