import { spawnSync } from "child_process";
import { existsSync, readFileSync, unlinkSync, writeFileSync } from "fs";
import type { Stats } from "fs";
import { readdir, readFile, stat } from "fs/promises";
import { randomUUID } from "crypto";
import os from "os";
import path from "path";

export interface PiSessionInfo {
  id: string;
  path: string;
  cwd: string;
  name?: string;
  created: string;
  modified: string;
  messageCount: number;
  preview: string;
}

/**
 * Pi stores sessions as JSONL files under ~/.pi/agent/sessions/<encoded-cwd>/.
 * The directory name is the cwd with path separators (and leading separators)
 * replaced by dashes, e.g. C:\Users\Chamb -> --C--Users-Chamb--.
 */
export function defaultSessionDir(): string {
  const configured = process.env.PI_CODING_AGENT_SESSION_DIR;
  if (configured) return configured;
  const agentDir = process.env.PI_CODING_AGENT_DIR || path.join(os.homedir(), ".pi", "agent");
  return path.join(agentDir, "sessions");
}

function decodeSessionDirName(dirName: string): string {
  // --C--Users-Chamb-- -> C:\Users\Chamb (Pi encodes both / and \ as -)
  return dirName.replace(/^-+/, "").replace(/-+$/, "").replace(/-+/g, path.sep);
}

function textOf(content: unknown): string {
  if (typeof content === "string") return content;
  if (Array.isArray(content)) {
    return content
      .filter((b) => b && typeof b === "object" && (b as any).type === "text")
      .map((b) => (b as any).text ?? "")
      .join(" ");
  }
  return "";
}

interface SessionFile {
  path: string;
  stat: Stats;
}

async function parseSessionFile(filePath: string, stat: Stats): Promise<PiSessionInfo | null> {
  try {
    const lines = (await readFile(filePath, "utf8")).split("\n");
    let id = "";
    let cwd = "";
    let created = "";
    let name: string | undefined;
    let messageCount = 0;
    let preview = "";

    for (const line of lines) {
      if (!line.trim()) continue;
      let record: any;
      try {
        record = JSON.parse(line);
      } catch {
        continue;
      }

      if (record.type === "session") {
        id = record.id ?? "";
        cwd = record.cwd ?? "";
        created = record.timestamp ?? "";
        continue;
      }
      if (record.type === "session_info") {
        // A later entry without a name is Pi clearing one ("an absent name means
        // it was cleared"), so it has to unset what an earlier entry set - last
        // entry in the file wins, exactly as it does for the conversation.
        name = typeof record.name === "string" ? record.name : undefined;
        continue;
      }
      if (record.type === "message" && record.message) {
        const role = record.message.role;
        if (role === "user" || role === "assistant") messageCount++;
        if (!preview && role === "user") {
          preview = textOf(record.message.content).slice(0, 160);
        }
      }
    }

    if (!id) id = path.basename(filePath, ".jsonl");
    if (!cwd) cwd = decodeSessionDirName(path.basename(path.dirname(filePath)));
    if (!created) created = stat.mtime.toISOString();

    return {
      id,
      path: filePath,
      cwd,
      name,
      created,
      modified: stat.mtime.toISOString(),
      messageCount,
      preview,
    };
  } catch {
    return null;
  }
}

/**
 * The working directory a saved session restores into.
 *
 * Pi reads this same field when it opens the file (`SessionManager.open` uses
 * the header's `cwd`, falling back to its own process cwd), and then runs the
 * whole session there. Returning undefined means "no recorded cwd", which is
 * exactly the case where Pi keeps the directory it already had - so the caller
 * can leave its own idea of the current directory alone.
 */
export function sessionCwdOf(sessionPath: string): string | undefined {
  try {
    for (const line of readFileSync(sessionPath, "utf8").split("\n")) {
      if (!line.trim()) continue;
      let record: any;
      try {
        record = JSON.parse(line);
      } catch {
        continue;
      }
      if (record.type === "session") {
        return typeof record.cwd === "string" && record.cwd
          ? record.cwd
          : undefined;
      }
      // The header comes first; stop at the conversation rather than reading a
      // long session file for one field.
      if (record.type === "message") return undefined;
    }
    return undefined;
  } catch {
    return undefined;
  }
}

/**
 * What each session file said, for as long as the file has not changed.
 *
 * A summary needs the whole file (the last name in it wins, and the messages are
 * counted), and an archive is hundreds of megabytes of files that never change
 * again. The read is held as a promise, so two clients opening the app together
 * share one instead of each starting their own.
 */
const summaries = new Map<
  string,
  { mtimeMs: number; size: number; info: Promise<PiSessionInfo | null> }
>();

function summaryOf(file: SessionFile): Promise<PiSessionInfo | null> {
  const known = summaries.get(file.path);
  if (known && known.mtimeMs === file.stat.mtimeMs && known.size === file.stat.size) {
    return known.info;
  }
  const info = parseSessionFile(file.path, file.stat);
  summaries.set(file.path, { mtimeMs: file.stat.mtimeMs, size: file.stat.size, info });
  // A file that could not be read this time may be readable the next.
  void info.then((result) => {
    if (!result && summaries.get(file.path)?.info === info) summaries.delete(file.path);
  });
  return info;
}

/**
 * List saved Pi sessions, most recently modified first.
 * When cwd is given, only sessions from that working directory are returned.
 *
 * Asynchronous throughout: this process also relays Pi's events to every open
 * browser, and while it reads an archive synchronously every chat is frozen.
 * Files are ordered by their stat before any is opened, so only as many are read
 * as the list has room for.
 */
export async function listPiSessions(
  options: { cwd?: string; limit?: number } = {},
): Promise<PiSessionInfo[]> {
  const root = defaultSessionDir();
  const wantedCwd = options.cwd ? path.resolve(options.cwd) : undefined;

  const dirs = (await readdir(root, { withFileTypes: true }).catch(() => []))
    .filter((entry) => entry.isDirectory() || entry.isSymbolicLink())
    .filter((entry) => !wantedCwd || path.resolve(decodeSessionDirName(entry.name)) === wantedCwd);

  const files: SessionFile[] = [];
  await Promise.all(
    dirs.map(async (dir) => {
      const dirPath = path.join(root, dir.name);
      const names = await readdir(dirPath).catch(() => [] as string[]);
      await Promise.all(
        names
          .filter((name) => name.endsWith(".jsonl"))
          .map(async (name) => {
            const filePath = path.join(dirPath, name);
            const found = await stat(filePath).catch(() => null);
            if (found) files.push({ path: filePath, stat: found });
          }),
      );
    }),
  );
  files.sort((a, b) => b.stat.mtimeMs - a.stat.mtimeMs);

  // Forget the files that are gone. Only a full listing can tell.
  if (!wantedCwd) {
    const present = new Set(files.map((file) => file.path));
    for (const known of summaries.keys()) if (!present.has(known)) summaries.delete(known);
  }

  const limit = options.limit ?? 50;
  const sessions: PiSessionInfo[] = [];
  // One at a time: parsing happens on the event loop, and the gap between two
  // files is where everything else this process does gets its turn.
  for (const file of files) {
    if (sessions.length >= limit) break;
    const info = await summaryOf(file);
    if (info) sessions.push(info);
  }
  return sessions;
}

/**
 * What a session is about, for naming it: the text of its user messages, oldest
 * first, cut off at `maxChars`. A title only needs enough of a conversation to
 * tell it apart from the others in the list, not all of it.
 */
export function sessionPromptExcerpt(filePath: string, maxChars = 2000): string {
  const parts: string[] = [];
  let used = 0;

  for (const line of readFileSync(filePath, "utf8").split("\n")) {
    if (!line.trim()) continue;
    let record: any;
    try {
      record = JSON.parse(line);
    } catch {
      continue;
    }
    if (record.type !== "message" || record.message?.role !== "user") continue;

    const text = textOf(record.message.content).trim();
    if (!text) continue;

    const room = maxChars - used;
    if (room <= 0) break;
    parts.push(text.slice(0, room));
    used += Math.min(text.length, room);
  }

  return parts.join("\n\n");
}

/**
 * Name a session that is not the one Pi is running (`session_info` on disk).
 *
 * Pi's own format is an appended entry rather than an edited header: a
 * `session_info` hanging off the last entry, with a fresh id. Appending keeps
 * every existing entry byte-for-byte where it was, which is the safe thing to
 * do to a file someone else may still be reading.
 *
 * Pass null to clear the name, which is what Pi does with an empty `name`.
 * Returns false when the file cannot be rewritten.
 */
export function setSessionNameOnDisk(filePath: string, name: string | null): boolean {
  try {
    const content = readFileSync(filePath, "utf8");
    const lines = content.split("\n").filter((line) => line.trim());

    let parentId: string | null = null;
    for (const line of lines) {
      let record: any;
      try {
        record = JSON.parse(line);
      } catch {
        continue;
      }
      if (typeof record?.id === "string" && record.id) parentId = record.id;
    }

    const id = randomUUID().replace(/-/g, "").slice(0, 8);
    const entry: Record<string, unknown> = {
      type: "session_info",
      id,
      parentId,
      timestamp: new Date().toISOString(),
    };
    if (name) entry.name = name;

    const prefix = content.endsWith("\n") || content === "" ? "" : "\n";
    writeFileSync(filePath, `${content}${prefix}${JSON.stringify(entry)}\n`);
    return true;
  } catch {
    return false;
  }
}

/**
 * Remove a session file, trying `trash` first and falling back to unlink.
 *
 * The same order Pi's own session picker uses, on purpose: a session deleted
 * from the app and one deleted from the TUI should end up in the same place,
 * and where a trashing tool exists that place is recoverable. A conversation is
 * the one thing here that cannot be re-derived.
 *
 * The caller is responsible for not handing it the file Pi is running - that one
 * is still open, and its history is still being appended to.
 */
export function deleteSessionOnDisk(
  filePath: string,
): { ok: boolean; method: "trash" | "unlink"; error?: string } {
  // A path beginning with "-" would otherwise read to trash as an option.
  const args = filePath.startsWith("-") ? ["--", filePath] : [filePath];
  const trashResult = spawnSync("trash", args, { encoding: "utf-8" });

  // Success from trash, or the file simply not being there afterwards.
  if (trashResult.status === 0 || !existsSync(filePath)) {
    return { ok: true, method: "trash" };
  }

  const trashHint = [
    trashResult.error?.message,
    trashResult.stderr?.trim()?.split("\n")[0],
  ]
    .filter((part): part is string => typeof part === "string" && part.length > 0)
    .join(" · ");

  try {
    unlinkSync(filePath);
    return { ok: true, method: "unlink" };
  } catch (err) {
    const unlinkError = err instanceof Error ? err.message : String(err);
    return {
      ok: false,
      method: "unlink",
      error: trashHint ? `${unlinkError} (trash: ${trashHint.slice(0, 200)})` : unlinkError,
    };
  }
}
