from fastapi import FastAPI, Depends
from pydantic import BaseModel
from typing import Optional

app = FastAPI(title="Notes FastAPI Demo")

class NoteCreate(BaseModel):
    title: str
    content: str
    tag: Optional[str] = "general"

def get_current_user():
    return {"user": "demo"}

@app.get("/notes")
async def list_notes(search: str = ""):
    """List saved notes with optional search query."""
    return []

@app.get("/notes/{note_id}")
async def get_note(note_id: str):
    """Fetch a single note by ID."""
    return {"id": note_id}

@app.post("/notes")
async def create_note(note: NoteCreate, user=Depends(get_current_user)):
    """Create a new note."""
    return note

@app.delete("/notes/{note_id}")
async def delete_note(note_id: str, user=Depends(get_current_user)):
    """Permanently delete a note."""
    return {"deleted": note_id}
