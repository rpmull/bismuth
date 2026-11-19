// Lists, maps and lambdas: filter, map, sortBy, join, find, and Map lookups.
//
//   bic run collections.bi

struct Item {
    str  name;
    int  cost;
    bool inStock;
}

fn main() -> {
    var items = List<Item>();
    ref items.push(Item { name: "sword", cost: 30, inStock: true });
    ref items.push(Item { name: "shield", cost: 20, inStock: false });
    ref items.push(Item { name: "bow", cost: 25, inStock: true });
    ref items.push(Item { name: "potion", cost: 5, inStock: true });

    print("{items.len} items, {items.countWhere(x => x.inStock)} in stock");
    let names = items.map(x => x.name);
    print("names {names}");
    let stockValue = items.filter(x => x.inStock).map(x => x.cost).sum();
    print("stock value {stockValue}");
    let byCost = items.sortBy((a, b) => a.cost < b.cost);
    print("cheapest first: {byCost.map(x => x.name).join(", ")}");
    let pricey = items.find(x => x.cost > 100);
    print("over 100: {pricey?.name ?? "none"}");

    var numbers = List<int>();
    for i in 1..=10 { ref numbers.push(i * i); }
    print("squares {numbers}");
    let evens = numbers.filter(n => n % 2 == 0);
    print("even squares {evens}, sum {evens.sum()}");
    ref numbers.reverse();
    print("reversed first {numbers.first() ?? 0}, last {numbers.last() ?? 0}");

    var stock = Map<str, int>();
    ref stock.set("apples", 12);
    ref stock.set("pears", 4);
    ref stock.set("apples", 9);
    print("apples {stock.get("apples") ?? 0}, plums {stock.get("plums") ?? 0}, kinds {stock.len}");
    for name in stock.keys().sorted() {
        print("  {name}: {stock.get(name) ?? 0}");
    }
}
