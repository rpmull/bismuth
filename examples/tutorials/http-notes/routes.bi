// routes.bi: the transport. Each handler decodes the request, calls the
// domain while holding the lock, and encodes the answer. Statuses are
// chosen in one place, toResponse.

import std.net.http;
import notes;
import pages;

fn toResponse(notes.NoteError e) : http.Response {
    match e {
        EmptyTitle => http.Response.text(400, "a note needs a title"),
        TitleTooLong(n) => http.Response.text(400, "titles are at most {notes.MAX_TITLE} characters, not {n}"),
        NotFound(id) => http.Response.text(404, "no note {id}"),
        BadId(text) => http.Response.text(400, "{text:?} is not a note id"),
    }
}

fn home(Mutex<notes.Notebook> book, view http.Request req) : http.Response {
    var List<notes.Note> all = [];
    book.lock(b => { all = b.all(); });
    http.Response.html(200, pages.index(all))
}

fn list(Mutex<notes.Notebook> book, view http.Request req) : http.Response {
    var List<notes.Note> all = [];
    book.lock(b => { all = b.all(); });
    http.Response.jsonOf(200, all)
}

fn create(Mutex<notes.Notebook> book, view http.Request req) : http.Response {
    let draft = match req.readJson<notes.Draft>() {
        Ok(d) => d,
        Err(e) => { return http.Response.text(400, "expected a JSON note: {e.message()}"); },
    };
    var Result<notes.Note, notes.NoteError> made = .Err(notes.NoteError.EmptyTitle);
    book.lock(b => { made = ref b.add(draft); });
    match made {
        Ok(n) => http.Response.jsonOf(201, n).withHeader("Location", "/notes/{n.id}"),
        Err(e) => toResponse(e),
    }
}

fn show(Mutex<notes.Notebook> book, view http.Request req) : http.Response {
    let id = match notes.parseId(req.param("id") ?? "") {
        Ok(id) => id,
        Err(e) => { return toResponse(e); },
    };
    var Result<notes.Note, notes.NoteError> found = .Err(notes.NoteError.NotFound(id));
    book.lock(b => { found = b.get(id); });
    match found {
        Ok(n) => http.Response.jsonOf(200, n),
        Err(e) => toResponse(e),
    }
}

fn remove(Mutex<notes.Notebook> book, view http.Request req) : http.Response {
    let id = match notes.parseId(req.param("id") ?? "") {
        Ok(id) => id,
        Err(e) => { return toResponse(e); },
    };
    var Result<notes.Note, notes.NoteError> gone = .Err(notes.NoteError.NotFound(id));
    book.lock(b => { gone = ref b.remove(id); });
    match gone {
        Ok(_) => http.Response.new(204),
        Err(e) => toResponse(e),
    }
}
