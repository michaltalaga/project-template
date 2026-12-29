import assert from "node:assert/strict";
import { test } from "node:test";
import { joinNotes } from "./joinNotes.ts";

/** A file of notes in two sections. */
const file = (decisions: string[], learned: string[] = ["- L1"]): string => ["# Notes", "", "## Decisions", "", ...decisions, "", "## Learned", "", ...learned, ""].join("\n");
const before = file(["- A", "- B"]);

test("both sides' new notes at the same place are kept", () => {
  assert.equal(joinNotes(before, file(["- A", "- B", "- ours"]), file(["- A", "- B", "- theirs"])), file(["- A", "- B", "- theirs", "- ours"]));
});

test("a note added beside one that the other side changed leaves only its changed version", () => {
  assert.equal(joinNotes(before, file(["- A", "- B, changed"]), file(["- A", "- new", "- B"])), file(["- A", "- new", "- B, changed"]));
  assert.equal(joinNotes(before, file(["- A", "- new", "- B"]), file(["- A", "- B, changed"])), file(["- A", "- B, changed", "- new"]));
});

test("a last note without a line's end isn't taken for changed", () => {
  assert.equal(joinNotes("- A", "- ours\n- A\n", "- A\n- theirs"), "- ours\n- A\n- theirs\n");
});

test("each note goes into the section it was written in", () => {
  assert.equal(joinNotes(before, file(["- A", "- B", "- ours"], ["- L0", "- L1"]), file(["- A", "- B"], ["- theirs", "- L1"])), file(["- A", "- B", "- ours"], ["- theirs", "- L0", "- L1"]));
});

test("a note that one side deleted is gone, also beside a new one", () => {
  assert.equal(joinNotes(before, file(["- A", "- B", "- ours"]), file(["- A"])), file(["- A", "- ours"]));
});

test("a note that both sides added is there once", () => {
  assert.equal(joinNotes(before, file(["- A", "- B", "- same", "- ours"]), file(["- A", "- B", "- same"])), file(["- A", "- B", "- same", "- ours"]));
});

test("a note that both sides changed, or one changed and the other deleted, is left to a person", () => {
  assert.equal(joinNotes(before, file(["- A", "- B, ours"]), file(["- A", "- B, theirs"])), undefined);
  assert.equal(joinNotes(before, file(["- A"]), file(["- A", "- B, theirs"])), undefined);
});

test("so is a change to more than notes on one side", () => {
  assert.equal(joinNotes(before, file(["- A", "- B", "- ours"]), `${before}\n## Preferences\n`), undefined);
});

test("notes that the two sides have in another order stay in ours, with the new ones put in", () => {
  assert.equal(joinNotes(before, file(["- A", "- B", "- ours"]), file(["- B", "- theirs", "- A"])), file(["- A", "- B", "- theirs", "- ours"]));
});

test("a note that stands twice, or in two sections, is there once", () => {
  assert.equal(joinNotes(before, file(["- A", "- B", "- same", "- A"]), file(["- A", "- B"], ["- L1", "- same"])), file(["- A", "- B", "- same"]));
});

test("a conflict left in the file before both sides, as git leaves one where they have several beginnings, isn't theirs", () => {
  assert.equal(joinNotes(file(["- A", "<<<<<<< ours", "- B", "=======", "- B, changed", ">>>>>>> theirs"]), file(["- A", "- B", "- B, changed", "- ours"]), file(["- A", "- B, changed", "- B", "- theirs"])), file(["- A", "- B", "- theirs", "- B, changed", "- ours"]));
});
