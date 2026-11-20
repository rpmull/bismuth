// The complete program of wiki/Data-Formats.md's CSV section: keep the two in
// step, so the page's code is known to run as printed.

import std.encoding.csv;

const SALES = "region,item,units,price
north,widget,12,2.50
south,widget,3,2.50
north,\"gadget, large\",1,19.99
east,widget,7,2.50
south,\"gadget, large\",2,19.99
";

fn main() : void ! csv.CsvError {
    var totals = Map<str, f64>();
    var regions = List<str>();
    var r = csv.parse(SALES, { header: true });
    ref r.header()?;
    let regionCol = r.column("region") ?? 0;
    let unitsCol = r.column("units") ?? 2;
    let priceCol = r.column("price") ?? 3;
    for row in r {
        let region = row[regionCol].str();
        let units = row[unitsCol].parseInt().or(0);
        let price = row[priceCol].parseFloat().or(0.0);
        if !totals.has(region) { ref regions.push(region); }
        ref totals.set(region, (totals.get(region) ?? 0.0) + f64(units) * price);
    }
    let e = r.err();
    if e != null { return e; }

    var w = csv.writer();
    ref w.writeRow(["region", "revenue"]);
    for region in regions {
        ref w.field(region);
        ref w.field("{totals.get(region) ?? 0.0:.2}");
        ref w.endRow();
    }
    printRaw(w.str());

    match csv.readAll("a,b\n1,\"2\n") {
        Ok(rows) => print("{rows}"),
        Err(err) => print("error: {err.message()}"),
    }
}
