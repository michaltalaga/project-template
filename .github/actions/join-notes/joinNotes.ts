// Notes are the lines of a list, one note a line: "- …". Everything else (the title, headings, blank lines) is the frame they stand in.
const isNote = (line: string): boolean => line.startsWith("- ");
const linesOf = (file: string): string[] => file.trimEnd().split("\n");
const frameOf = (lines: string[]): string => lines.filter((line) => !isNote(line)).join("\n");

/**
 * Joins what two sides did to one file of notes, given as it was before both: our file with their new, changed and
 * deleted notes put in. Undefined where that takes a person or Claude: both sides changed or deleted the same note, the
 * notes were put in another order, or more than notes changed. How a file ends doesn't count: without a line's end, git takes
 * its last note for changed by whoever adds one.
 */
export function joinNotes(before: string, ours: string, theirs: string): string | undefined {
  const old = linesOf(before);
  const joined = linesOf(ours);
  const incoming = linesOf(theirs);
  if (frameOf(joined) !== frameOf(old) || frameOf(incoming) !== frameOf(old)) return undefined;

  // A changed note is an old one gone and a new one in its place.
  const goneFromTheirs = old.filter((line) => !incoming.includes(line));
  if (goneFromTheirs.some((line) => !joined.includes(line))) return undefined;

  let next = 0;
  for (const line of incoming) {
    if (joined.includes(line)) {
      const place = joined.indexOf(line, next);
      if (place === -1) return undefined;
      next = place + 1;
    } else if (!old.includes(line)) {
      joined.splice(next, 0, line);
      next += 1;
    }
  }
  return `${joined.filter((line) => !goneFromTheirs.includes(line)).join("\n")}\n`;
}
