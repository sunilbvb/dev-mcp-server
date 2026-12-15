const express = require('express');
const app = express();
app.use(express.json());

let notes = [
  { id: '1', title: 'Welcome to dev-mcp', body: 'Scan -> Capability Report -> Generate -> Chat', tag: 'intro' },
  { id: '2', title: 'Safety First', body: 'Read-only operations are enabled by default; DELETE stays off.', tag: 'security' }
];

// List all notes or filter by query or tag
app.get('/notes', (req, res) => {
  const { q, tag } = req.query;
  let result = notes;
  if (q) result = result.filter(n => n.title.toLowerCase().includes(q.toLowerCase()) || n.body.toLowerCase().includes(q.toLowerCase()));
  if (tag) result = result.filter(n => n.tag === tag);
  res.json(result);
});

// Get a single note by ID
app.get('/notes/:id', (req, res) => {
  const note = notes.find(n => n.id === req.params.id);
  if (!note) return res.status(404).json({ error: 'Not found' });
  res.json(note);
});

// Create a new note
app.post('/notes', (req, res) => {
  const { title, body, tag } = req.body;
  const note = { id: String(notes.length + 1), title, body, tag: tag || 'general' };
  notes.push(note);
  res.status(201).json(note);
});

// Update an existing note
app.patch('/notes/:id', (req, res) => {
  const note = notes.find(n => n.id === req.params.id);
  if (!note) return res.status(404).json({ error: 'Not found' });
  const { title, body, tag } = req.body;
  if (title !== undefined) note.title = title;
  if (body !== undefined) note.body = body;
  if (tag !== undefined) note.tag = tag;
  res.json(note);
});

// Delete a note permanently
app.delete('/notes/:id', (req, res) => {
  notes = notes.filter(n => n.id !== req.params.id);
  res.status(204).end();
});

// Admin purge all notes
app.post('/admin/notes/purge', (req, res) => {
  notes = [];
  res.json({ purged: true });
});

app.listen(3000, () => console.log('Notes API listening on http://localhost:3000'));
