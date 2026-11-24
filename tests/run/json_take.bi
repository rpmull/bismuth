// json.Value's take API: take, takeKey, takeAt, takeItems and
// takeMembers move a subtree out of a parsed document instead of copying
// it, leaving Null, an empty array or object, or the document without the
// member.
import std.encoding.json;
fn main() : void ! json.JsonError {
    var doc = json.parse("\{\"a\": [1, 2, \{\"b\": \"x\"\}], \"c\": \{\"d\": true\}, \"c\": 5, \"e\": \"s\"\}")?;
    let a = ref doc.takeKey("a");
    print("{doc.toJson()} | {a?.toJson() ?? "-"}");
    var arr = a ?? json.array();
    let third = ref arr.takeAt(2);
    print("{arr.toJson()} | {third?.toJson() ?? "-"} | {(ref arr.takeAt(9)) == null}");
    let items = ref arr.takeItems();
    print("{items.len()} {arr.toJson()}");
    let all = ref doc.take();
    print("{doc.toJson()} | {all.toJson()}");
    var all2 = all;
    let ms = ref all2.takeMembers();
    print("{ms.len()} {all2.toJson()} {ms[0].key}");
}
