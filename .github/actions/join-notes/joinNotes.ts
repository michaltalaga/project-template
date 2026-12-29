// Notes are the lines of a list, one note a line: "- …". Everything else (the title, headings, blank lines) is the frame they stand in.
const isNote = (line: string): boolean => line.startsWith("- ");
const linesOf = (file: string): string[] => file.trimEnd().split("\n");
const frameOf = (lines: string[]): string[] => lines.filter((line) => !isNote(line));

/** The notes by where they stand: those before the first line of the frame, then those after each of its lines. */
function groupsOf(lines: string[]): string[][] {
  const groups: string[][] = [[]];
  for (const line of lines) {
    if (isNote(line)) groups.at(-1)?.push(line);
    else groups.push([]);
  }
  return groups;
}

/** Puts a new note of the other side after the nearest one before it there that we have as well, or first in its place. */
function putIn(notes: string[], incoming: string[], note: string): void {
  const before = incoming.slice(0, incoming.indexOf(note)).findLast((line) => notes.includes(line));
  notes.splice(before === undefined ? 0 : notes.indexOf(before) + 1, 0, note);
}

/**
 * Joins what two sides did to one file of notes, given as it was before both: our file with their new, changed and
 * deleted notes put in. Undefined where that takes a person or Claude: both sides changed or deleted the same note, or
 * their files differ in more than notes. The order of notes means nothing, so ours stays, and each is there once: work
 * that took in the same notes by other ways has them in another order, or in two places. How a file ends doesn't count.
 */
export function joinNotes(before: string, ours: string, theirs: string): string | undefined {
  const old = linesOf(before).filter(isNote);
  const [mine, incoming] = [linesOf(ours), linesOf(theirs)];
  const frame = frameOf(mine);
  if (frame.join("\n") !== frameOf(incoming).join("\n")) return undefined;

  // A changed note is an old one gone and a new one in its place.
  const goneFromTheirs = old.filter((note) => !incoming.includes(note));
  if (goneFromTheirs.some((note) => !mine.includes(note))) return undefined;

  const groups = groupsOf(mine);
  for (const [place, notes] of groupsOf(incoming).entries()) {
    for (const note of notes) {
      if (!old.includes(note) && !groups.some((group) => group.includes(note))) putIn(groups[place] ?? [], notes, note);
    }
  }
  const done = new Set(goneFromTheirs);
  const once = (note: string): boolean => {
    if (done.has(note)) return false;
    done.add(note);
    return true;
  };
  const joined = groups.flatMap((notes, place) => [...(place === 0 ? [] : [frame[place - 1] ?? ""]), ...notes.filter(once)]);
  return `${joined.join("\n")}\n`;
}
