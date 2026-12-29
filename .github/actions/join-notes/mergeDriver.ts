// Git's merge driver for the notes, run as `node mergeDriver.ts %O %A %B`: the file before both sides, ours and theirs.
// The result goes into ours; ending with 1 tells git that it is a conflict, with git's own marks in it.
import { spawnSync } from "node:child_process";
import { readFileSync, writeFileSync } from "node:fs";
import { joinNotes } from "./joinNotes.ts";

const [before, ours, theirs] = process.argv.slice(2);
if (before === undefined || ours === undefined || theirs === undefined) throw new Error("Usage: node mergeDriver.ts <before> <ours> <theirs>");

const read = (file: string): string => readFileSync(file, "utf8");
const joined = joinNotes(read(before), read(ours), read(theirs));
// Git's own merge takes changes to the rest of the file, but leaves a note twice where both sides have it in another place.
if (joined !== undefined) writeFileSync(ours, joined);
else if (spawnSync("git", ["merge-file", "--quiet", ours, before, theirs]).status !== 0) process.exitCode = 1;
