// The only two things pi can do while it looks for other views on a video: search YouTube and read what a
// video says. It reads the words of strangers, so it gets no shell and no files.
import { execFile } from "node:child_process";
import { mkdtemp, readdir, readFile, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { promisify } from "node:util";
import { Type } from "@earendil-works/pi-ai";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

const run = promisify(execFile);
const says = (text: string) => ({ content: [{ type: "text" as const, text }], details: {} });

export default function (pi: ExtensionAPI) {
  pi.registerTool({
    name: "search",
    label: "Search",
    description: "Searches YouTube. One video a line: id, length, channel, title.",
    parameters: Type.Object({ words: Type.String() }),
    async execute(_id, { words }, signal) {
      const { stdout } = await run(
        "yt-dlp",
        ["--flat-playlist", "--print", "%(id)s\t%(duration_string)s\t%(channel)s\t%(title)s", "--", `ytsearch10:${words}`],
        { signal },
      );
      return says(stdout || "Nothing found.");
    },
  });

  pi.registerTool({
    name: "transcript",
    label: "Transcript",
    description: "What is said in a video, after its channel and title. Each line starts with the second it is said at.",
    parameters: Type.Object({ id: Type.String({ pattern: "^[A-Za-z0-9_-]{11}$" }) }),
    async execute(_id, { id }, signal) {
      const dir = await mkdtemp(join(tmpdir(), "reel-"));
      try {
        const { stdout } = await run(
          "yt-dlp",
          ["--skip-download", "--no-simulate", "--print", "%(channel)s: %(title)s", "--write-subs", "--write-auto-subs", "--sub-langs", "en,en-US,en-GB,.*-orig",
            "--sub-format", "json3", "-o", join(dir, "said"), "--", `https://www.youtube.com/watch?v=${id}`],
          { signal },
        );
        const file = (await readdir(dir)).sort()[0];
        if (!file) return says(`${stdout}No transcript.`);
        const lines: string[] = [];
        let from = -Infinity;
        for (const event of JSON.parse(await readFile(join(dir, file), "utf8")).events) {
          const text = (event.segs ?? []).map((s: { utf8?: string }) => s.utf8 ?? "").join("").replace(/\s+/g, " ").trim();
          if (!text) continue;
          const at = Math.floor(event.tStartMs / 1000);
          if (at - from >= 20) {
            lines.push(`${at} ${text}`);
            from = at;
          } else lines[lines.length - 1] += ` ${text}`;
        }
        return says(`${stdout}${lines.join("\n")}`);
      } finally {
        await rm(dir, { recursive: true, force: true });
      }
    },
  });
}
