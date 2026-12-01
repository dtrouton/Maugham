# The text decides the status: starting point for replacing RULING-33

Status: superseded 2026-12-01. RULING-33 is withdrawn and the repair removed (`../specs/2026-12-01-remove-reject-repair-design.md`); nothing else here was built.

## Direction

Where an accept put words in the text, a reject made without knowing of it does not remove them. The note shows as accepted, with "Also rejected on another device". The existing Revert takes the words out. No merge removes words to settle a note.

## Why

- RULING-33 was ruled from a model (`formal/AnnotationRace.tla`) whose actions are lifecycle only. It has no typing in it.
- `repairRejectedButSplicedAnnotations` decides by `live == accept.next`, so it cannot tell the writer's typing from the accept's own text. Type the suggested change by hand, reject the note, and the next merge restores the old text (three throwaway probes failed on be68747d). Released builds have this.
- A stand-down ("any later line wrote the paragraph", 8975281f) was built, reviewed and reverted (57b53516). The review traced two ways it still replaces typed words, from code and not run. The premises were checked in source: `PendingBuffer` keeps the first `prior`; neither reject nor the accept refusal flushes the burst; echoes were excused per device, for all time.

## Evidence

Denver's three recent projects were counted on 2026-11-30, with permission: ids, kinds, devices and markers only. Two have op logs. There were no `reject_convergence` lines, and no note had both a text-carrying accept and a reject, among 181 notes whose accept wrote text and 15 rejects. Undecoded lines were all seals; a planted control was detected. Limits: recents on one Mac, and only lines that reached it.

## To settle in the spec

1. Telling a reject that did not know of the accept from one that did (accept, reopen, reject). Clocks are per device and per process.
2. What an older build shows, and the repair it still runs when it merges. Does this need a schema bump and a paired release?
3. Text an old repair already removed (`reject_convergence` lines stay in the fold).
4. RULING-57, RULING-58 and rewind's stranded-accept rules, which share the status question.
5. The TLA+ model: replace its invariant, and add a write action.
6. Found in review, separate from the ruling: the merge load can assign derived paragraphs over text typed during the load (`Document+ExternalChange`); a refused redo is only logged.
