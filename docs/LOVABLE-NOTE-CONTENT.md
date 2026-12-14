# Lovable prompt: return a note's current text from `GET /notes/{id}`

**Why:** the Mac app's new **Regenerate → "What would you like to change?"** revises a lesson's notes and
replaces them on LetsMeet with the existing `PATCH /notes/{id}`. Replacing already works. What's missing is a way
for the app to *read* the note as it is now. Without it, the app revises its own saved copy, so any edits made
in Admin Tools would be lost. (It does warn first: the version check makes the replacement stop with a conflict
if the website's version has changed.)

**What's needed:** one read-only addition to an endpoint that already exists. Nothing else changes.

---

Copy everything below the line into Lovable.

---

Please add an optional `include=content` query parameter to the existing Lesson Notes API endpoint
`GET /notes/{note_id or submission_id}` (the one the Mac app uses to check a note's status). Do not change
anything else about this endpoint, the other endpoints, the database or the approval flow.

**Behaviour**

1. Without `include=content`, the response must stay exactly as it is today.
2. With `?include=content`, add one extra field, `content`, to the same JSON response:

```json
{
  "note_id": "…",
  "submission_id": "…",
  "status": "pending",
  "version": 7,
  "...": "all existing fields unchanged",
  "content": {
    "title": "Language Paper 1, Question 4: evaluating a text",
    "summary": "## Overview\nWe worked on …",
    "private_notes": "Daniel rushes the final paragraph …",
    "version": 7,
    "updated_at": "2026-12-14T16:05:00Z",
    "updated_by": "George Hall"
  }
}
```

- `title`: the note's current title.
- `summary`: the note's current pupil-facing body, as the same Markdown the app sent in `summary` with
  `POST /notes` or `PATCH /notes/{id}`, **including any edits made in Admin Tools since**.
- `private_notes`: the current private tutor notes, or `null` if there are none. These are never shown to pupils.
- `version`: the same content version used for `PATCH` conflict checks (identical to the top-level `version`).
- `updated_at`: ISO 8601 time of the last content change.
- `updated_by`: display name of whoever last changed the content (the app, or the admin who edited it), or
  `null` if not known.

3. Do **not** include the transcript in `content`. It can be very large, and the app already has it.
4. If the note has been deleted, keep today's behaviour (404 / `status: "deleted"`) and don't include `content`.

**Security**

- Same authentication as today (the Lesson Notes API key, `Authorization: Bearer …`). Only notes belonging to
  that key's account can be read.
- This is read-only. It must not change the note, its status, its version or its files.
- Don't log the note text.

**Tests to add**

- Without `include`, the response is byte-for-byte the same as before.
- With `include=content`, `content.title`/`summary`/`private_notes`/`version` match the stored note, and
  `content.version` equals the top-level `version`.
- After an admin edits the note in Admin Tools, `content.summary` shows the edited text and `version` has
  increased.
- A deleted note returns 404 / `deleted` without `content`.
- Another account's note id returns 404.

---

## After it's live

Nothing to do in the app. From 2.3 on, Regenerate asks LetsMeet for the current text when you open it on an
uploaded lesson:

- If it arrives, the sheet says *"Changes start from the notes as they are on LetsMeet now"*, and the
  replacement is based on that version, so your Admin Tools edits are kept and changed as you asked.
- Until then, it says *"Changes start from the notes saved on this Mac"*, and the existing conflict check
  protects any website edits.
