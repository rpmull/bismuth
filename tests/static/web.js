// what the web test program imports from JavaScript (tests/static/web.bi)
env.js_note = function (x) { B.notes = (B.notes || 0) + x; };
env.js_notes = function () { return B.notes | 0; };
env.js_twice = function (x) { return 2 * x; };
