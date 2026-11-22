// notes.bi: the domain. What a note is, which notes are valid, and the
// notebook that holds them. No HTTP, no JSON, no locks: everything here
// can be called straight from a test.

const MAX_TITLE = 80;

struct Note {
    int id;
    str title;
    str body = "";
}

// Draft is what a client asks for: a note without an id yet.
struct Draft {
    str title;
    str body = "";
}

enum NoteError {
    EmptyTitle,
    TitleTooLong(int len),
    NotFound(int id),
    BadId(str text),
}

// check trims a draft and says whether it can become a note.
fn check(Draft d) : Draft ! NoteError {
    let title = d.title.trim();
    if title.isEmpty() { return NoteError.EmptyTitle; }
    if title.charCount() > MAX_TITLE { return NoteError.TitleTooLong(title.charCount()); }
    Draft { title: title, body: d.body.trim() }
}

fn parseId(str text) : int ! NoteError {
    match text.parseInt() {
        Ok(n) => n > 0 ? n : NoteError.BadId(text),
        Err(_) => NoteError.BadId(text),
    }
}

struct Notebook {
    Map<int, Note> byId = Map<int, Note>();
    int nextId = 1;
}

impl Notebook {
    fn add(ref self, Draft d) : Note ! NoteError {
        let ok = check(d)?;
        let note = Note { id: self.nextId, title: ok.title, body: ok.body };
        ref self.byId.set(note.id, note);
        self.nextId += 1;
        note
    }

    fn get(view self, int id) : Note ! NoteError {
        let n = self.byId.get(id);
        if n == null { return NoteError.NotFound(id); }
        n
    }

    fn remove(ref self, int id) : Note ! NoteError {
        let n = self.get(id)?;
        ref self.byId.remove(id);
        n
    }

    // all lists the notes oldest first.
    fn all(view self) : List<Note> {
        self.byId.values().sortBy((a, b) => a.id < b.id)
    }
}
