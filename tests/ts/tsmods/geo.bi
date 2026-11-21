// geo: types of another module for ts_generics.bi.

// A point on the map.
@ts
struct Point {
    f64 lat;
    f64 lon;
}

// Not marked: a marked type that uses it brings it along.
enum Unit { Metres, Feet }
