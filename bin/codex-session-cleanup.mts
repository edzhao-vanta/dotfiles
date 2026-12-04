#!/usr/bin/env node

import { spawnSync } from "node:child_process";
import { realpathSync, statSync } from "node:fs";
import { homedir } from "node:os";
import { isAbsolute, join, relative, resolve, sep } from "node:path";
import { DatabaseSync } from "node:sqlite";

const args = process.argv.slice(2);
if (args.length > 1 || (args.length === 1 && args[0] !== "--apply")) {
  console.error("Usage: codex-session-cleanup.mts [--apply]");
  process.exit(2);
}

const codexHomeSetting = resolve(process.env.CODEX_HOME || join(homedir(), ".codex"));
const codexHome = realpathSync(codexHomeSetting);
const sqliteHome = process.env.CODEX_SQLITE_HOME || codexHome;
const database = new DatabaseSync(join(sqliteHome, "state_5.sqlite"), {
  readOnly: true,
  timeout: 5000,
});
const day = 24 * 60 * 60 * 1000;
const inactivityCutoff = Date.now() - 7 * day;
const archiveCutoff = Date.now() - 30 * day;
const apply = args[0] === "--apply";

type Session = {
  id: string;
  archived: number;
  archivedAt: number | null;
  lastActivity: number;
  rolloutPath: string;
  pinned: number;
};

const sessions = database.prepare(`
  SELECT id, archived
  FROM threads
  WHERE attached_thread_parent_id IS NULL
    AND id NOT IN (SELECT child_thread_id FROM thread_spawn_edges)
    AND (
      (archived = 0 AND max(updated_at, coalesce(recency_at, updated_at)) < ?)
      OR (archived = 1 AND archived_at > 0 AND archived_at < ?)
    )
  ORDER BY archived DESC, updated_at
`).all(inactivityCutoff / 1000, archiveCutoff / 1000) as Pick<Session, "id" | "archived">[];

// Codex cascades retention operations to spawned threads and deletion to saved side chats.
const family = database.prepare(`
  WITH RECURSIVE related(id) AS (
    SELECT ?
    UNION
    SELECT edges.child_thread_id
    FROM thread_spawn_edges AS edges JOIN related ON edges.parent_thread_id = related.id
    UNION
    SELECT side.id
    FROM threads AS side JOIN related ON side.attached_thread_parent_id = related.id
    WHERE ?
  )
  SELECT related.id, archived, archived_at AS archivedAt, rollout_path AS rolloutPath,
         max(updated_at * 1000, coalesce(updated_at_ms, 0),
             coalesce(recency_at * 1000, 0), coalesce(recency_at_ms, 0)) AS lastActivity,
         coalesce(is_pinned, 0) OR coalesce(lower(thread_sections.name) = 'pinned', 0) AS pinned
  FROM related
  LEFT JOIN threads ON threads.id = related.id
  LEFT JOIN thread_sections ON thread_sections.id = threads.thread_section_id
`);

function eligible(session: Session, deleting: boolean): boolean {
  if (session.pinned || !session.rolloutPath) return false;
  if (!deleting && session.archived === 1) return true;
  if (session.archived !== (deleting ? 1 : 0)) return false;

  // EFS can preserve a file's timestamps on rename. Codex records the archive date.
  if (deleting && !(session.archivedAt && session.archivedAt * 1000 < archiveCutoff)) {
    return false;
  }

  const directory = join(codexHome, deleting ? "archived_sessions" : "sessions");
  let path: string;
  try {
    path = realpathSync(resolve(session.rolloutPath));
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code === "ENOENT") return false;
    throw error;
  }
  const location = relative(directory, path);
  if (!location || location === ".." || location.startsWith(`..${sep}`) || isAbsolute(location)) {
    return false;
  }

  const file = statSync(path, { throwIfNoEntry: false });
  const cutoff = deleting ? archiveCutoff : inactivityCutoff;
  return Boolean(file?.isFile() && Math.max(session.lastActivity, file.mtimeMs) < cutoff);
}

let archives = 0;
let deletions = 0;
let failures = 0;
for (const session of sessions) {
  if (!/^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(session.id)) continue;
  const deleting = session.archived === 1;
  const relatives = family.all(session.id, Number(deleting)) as Session[];
  if (relatives.find((relative) => relative.id === session.id)?.archived !== session.archived ||
      !relatives.every((relative) => eligible(relative, deleting))) continue;

  const action = deleting ? "delete" : "archive";
  if (apply) {
    const flags = deleting ? ["--force"] : [];
    const result = spawnSync("codex", [action, session.id, ...flags], {
      cwd: homedir(),
      env: { ...process.env, CODEX_HOME: codexHomeSetting },
      stdio: ["ignore", "ignore", "inherit"],
      timeout: 60_000,
    });
    if (result.status !== 0) {
      failures++;
      console.error(`Codex could not ${action} session ${session.id}: ${result.error ?? result.status}`);
      continue;
    }
  }
  if (deleting) deletions++;
  else archives++;
}

database.close();
const counts = apply ? `${archives} archived, ${deletions} deleted` : `${archives} to archive, ${deletions} to delete`;
console.log(`${new Date().toISOString()} ${apply ? "Completed" : "Dry run"}: ${counts}, ${failures} failures`);
if (failures > 0) process.exitCode = 1;
