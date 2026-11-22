// pages.bi: HTML. Functions from data to text; nothing here knows where
// the data came from or where the text goes.

import notes;

// escape makes text safe to put between HTML tags or in a quoted
// attribute.
fn escape(str s) : str {
    var b = StrBuf.new();
    for c in s.chars() {
        match c {
            '&' => ref b.write("&amp;"),
            '<' => ref b.write("&lt;"),
            '>' => ref b.write("&gt;"),
            '"' => ref b.write("&quot;"),
            '\'' => ref b.write("&#39;"),
            _ => ref b.writeChar(c),
        }
    }
    b.str()
}

fn index(view List<notes.Note> all) : str {
    var b = StrBuf.new();
    ref b.write("<!doctype html>\n<title>notes</title>\n<h1>Notes</h1>\n");
    if all.isEmpty() {
        ref b.write("<p>No notes yet.</p>\n");
    }
    ref b.write("<ul>\n");
    for n in all {
        ref b.write("  <li><a href=\"/notes/{n.id}\">{escape(n.title)}</a></li>\n");
    }
    ref b.write("</ul>\n");
    b.str()
}
