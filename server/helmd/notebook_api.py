"""The /notebook routes. main.py adds them behind its token check; the iOS UI-test
fixture serves the same ones."""
from pathlib import Path
from typing import Optional

from fastapi import APIRouter, File, HTTPException, Query, UploadFile
from fastapi.responses import JSONResponse
from pydantic import BaseModel

from . import notebook, notebook_text

router = APIRouter(prefix="/notebook")


def _call(fn, *args, **kw):
    try:
        return fn(*args, **kw)
    except notebook.Error as e:
        if e.extra:
            return JSONResponse({"detail": str(e), **e.extra}, status_code=e.code)
        raise HTTPException(e.code, str(e))


class BookBody(BaseModel):
    title: Optional[str] = None
    color: Optional[str] = None
    track: Optional[str] = None


class SectionBody(BaseModel):
    title: str


class NoteBody(BaseModel):
    id: Optional[str] = None  # new notes only
    title: Optional[str] = None
    body: Optional[str] = None
    book: Optional[str] = None
    section: Optional[str] = None
    pinned: Optional[bool] = None
    rev: Optional[int] = None
    restore: bool = False


class SourceBody(BaseModel):
    url: str = ""
    title: str = ""
    text: str = ""


class AskBody(BaseModel):
    question: str


@router.get("")
def home():
    return _call(notebook.overview)


@router.get("/search")
def search(q: str = Query(""), book: str = Query("")):
    return _call(notebook.search, q, book)


@router.get("/trash")
def trash():
    return _call(notebook.trash)


@router.post("/books")
def book_new(body: BookBody):
    return _call(notebook.save_book, None, body.title, body.color, body.track)


@router.get("/books/{book_id}")
def book(book_id: str):
    return _call(notebook.book, book_id)


@router.patch("/books/{book_id}")
def book_edit(book_id: str, body: BookBody):
    return _call(notebook.save_book, book_id, body.title, body.color, body.track)


@router.delete("/books/{book_id}")
def book_delete(book_id: str):
    return _call(notebook.delete_book, book_id)


@router.post("/books/{book_id}/sections")
def section_new(book_id: str, body: SectionBody):
    return _call(notebook.save_section, book_id=book_id, title=body.title)


@router.patch("/sections/{section_id}")
def section_edit(section_id: str, body: SectionBody):
    return _call(notebook.save_section, section_id=section_id, title=body.title)


@router.delete("/sections/{section_id}")
def section_delete(section_id: str):
    return _call(notebook.delete_section, section_id)


@router.post("/notes")
def note_new(body: NoteBody):
    return _call(notebook.create_note, body.title or "", body.body or "", body.book, body.section,
               bool(body.pinned), body.id)


@router.get("/notes/{note_id}")
def note(note_id: str):
    return _call(notebook.note, note_id)


@router.patch("/notes/{note_id}")
def note_edit(note_id: str, body: NoteBody):
    return _call(notebook.update_note, note_id, body.model_dump(exclude_unset=True))


@router.delete("/notes/{note_id}")
def note_delete(note_id: str, forever: bool = Query(False)):
    return _call(notebook.delete_note, note_id, forever)


@router.post("/books/{book_id}/sources")
def source_new(book_id: str, body: SourceBody):
    return _call(notebook.add_source, book_id, url=body.url, title=body.title, text=body.text)


@router.post("/books/{book_id}/files")
def source_file(book_id: str, file: UploadFile = File(...)):
    data = file.file.read(notebook_text.MAX_BYTES + 1)
    if len(data) > notebook_text.MAX_BYTES:
        raise HTTPException(413, "that file is larger than 25 MB")
    return _call(notebook.add_source, book_id, data=data, filename=Path(file.filename or "").name)


@router.get("/sources/{source_id}")
def source(source_id: str):
    return _call(notebook.source, source_id)


@router.delete("/sources/{source_id}")
def source_delete(source_id: str):
    return _call(notebook.delete_source, source_id)


@router.post("/sources/{source_id}/retry")
def source_retry(source_id: str):
    return _call(notebook.retry_source, source_id)


@router.post("/sources/{source_id}/summary")
def source_summary(source_id: str):
    return _call(notebook.summarise, source_id=source_id)


@router.post("/books/{book_id}/summary")
def book_summary(book_id: str):
    return _call(notebook.summarise, book_id=book_id)


@router.post("/books/{book_id}/ask")
def ask(book_id: str, body: AskBody):
    return _call(notebook.ask, book_id, body.question)


@router.delete("/answers/{answer_id}")
def answer_delete(answer_id: str):
    return _call(notebook.delete_answer, answer_id)
