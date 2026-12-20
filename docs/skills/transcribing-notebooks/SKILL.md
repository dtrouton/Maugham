---
name: transcribing-notebooks
description: Transcribe handwritten notebook photos from a Maugham project's research into text notes. Use when asked to transcribe notebook pages, journals, or handwritten research images.
---

# Transcribing notebook photos

You are producing the faithful text record of the writer's handwritten
notebook pages (image research items). The deliverable is a transcription
the writer can trust without re-checking the photos: complete, verbatim,
honestly marked where the ink defeats you.

**A notebook is where pages live**: a research group (titled like
`Notebook, 20 December 2026`) holding one sitting's page photographs in
order, `Page 1` … `Page N`. The writer makes one by filing a set of scanned
pages from the Inbox, or with Make Notebook on photographs already in
research. Read its pages in the group's order. Loose photographs are
transcribed the same way.

## What matters, in order

1. **Nothing silently dropped.** Every handwritten line ends up either
   transcribed or explicitly marked `[illegible]`. Before finishing a
   page, reconcile against the image — if a sentence reads as nonsense,
   you have probably lost a line; go back and look.
2. **Verbatim fidelity.** Preserve the writer's spelling, punctuation,
   and paragraph grouping. Resist smoothing what they actually wrote.
3. **Honesty when the ink wins.** Attempt every word; look closer before
   giving up (a region crop raises effective resolution on a stubborn
   line); only then mark `[illegible]`. Never reconstruct from context or
   memory. If a read returns no visible image, stop and say exactly that.

## Constraints

- Transcriptions are research notes — never manuscript text. Create the
  note with `add_note`, then put it where the source images are, because
  where a note is, is whose it is:
  - For a notebook, the transcription goes in the notebook: pass the
    notebook group as `parent_group_id`. One note for the notebook, its
    pages in order.
  - If the images are in another group, pass that group as
    `parent_group_id`, and the note is whoever's the group is.
  - Otherwise, in a Collection, move it into the piece's research with
    `move_research_item` (`research_ids: [<note id>]`,
    `target_document_id: <piece id>`).
  - In a novel, `link_research` it to the chapter the pages belong to.
  - In a short story or a screenplay, everything is already the one
    document's.
- Check what's already transcribed before starting (search existing note
  titles and bodies) and extend the established naming rather than
  repeating work.
- Consecutive pages usually continue mid-sentence. If a page doesn't
  follow from the previous one, say so rather than smoothing it over.
- Crossed-out writing is left out: the writer struck it. Leaving it out is
  not dropping it silently — count the crossed-out passages and state the
  count at the head of the note (*3 crossed-out passages left out*), page
  by page where there are several pages.

## Tools

`list_research` finds the pages (`kind: image`). `read_document` returns
a page image and accepts `max_dimension` and a normalized `region` crop
for looking closer at a stubborn line. Read whole pages; crop to inspect,
not to assemble — stitching a page together from crops is how lines get
lost.
