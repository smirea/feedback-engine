---
"@stefan.inc/feedback-engine": minor
---

Text can reference a drawing: after typing `@`, pick **Draw** and the first stroke inserts a token such as `@2_Drawing`, with its own number and color, that later strokes extend. The JSON export lists it under `references` with `target: 0` and its `strokes`, and the image export draws it with its `@N` tag. An item with a drawing can now be added without any text, so its `text` may be empty.
