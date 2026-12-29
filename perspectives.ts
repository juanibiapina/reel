// The only two things pi can do while it looks for other views on a video. The open reel does both, as the
// person signed in to it. pi reads the words of strangers, so it gets no shell, no files and no network.
import { execFile } from "node:child_process";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { Type } from "@earendil-works/pi-ai";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

const reel = join(fileURLToPath(import.meta.url), "../../MacOS/reel");

async function ask(signal: AbortSignal | undefined, ...words: string[]) {
  const { stdout } = await promisify(execFile)(reel, words, { signal, maxBuffer: 16 * 1024 * 1024 });
  return { content: [{ type: "text" as const, text: stdout || "Nothing found." }], details: {} };
}

export default function (pi: ExtensionAPI) {
  pi.registerTool({
    name: "search",
    label: "Search",
    description: "Searches YouTube. One video a line: id, length, channel, title.",
    parameters: Type.Object({ words: Type.String() }),
    execute: (_id, { words }, signal) => ask(signal, "find", words),
  });

  pi.registerTool({
    name: "transcript",
    label: "Transcript",
    description: "What is said in a video, one line at a time: when, text.",
    parameters: Type.Object({ id: Type.String({ description: "The video's id" }) }),
    execute: (_id, { id }, signal) => ask(signal, "transcript", id),
  });
}
