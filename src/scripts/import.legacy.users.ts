import * as fs from "node:fs/promises";
import { z } from "zod";
import { Transaction } from "sequelize";
import { db } from "@config/db.config";
import { User } from "@models/user.model";
import { Project } from "@models/project.model";

// copies users and their projects from the old database into the current schema....
// the data lives in a json file kept off the repo, it has emails and api keys....
//
//   dry run (default, writes nothing):
//     node --env-file=.env --import tsx src/scripts/import.legacy.users.ts legacy.json
//   apply, after running deploy/backup.sh:
//     node --env-file=.env --import tsx src/scripts/import.legacy.users.ts legacy.json --apply
//
// on apply it writes legacy.json.revert.sql with deletes for exactly the rows it added....

const PublicId = z.string().regex(/^[A-Za-z0-9_-]{21}$/, "public_id must be 21 nanoid characters");
const OldDate = z.coerce.date().refine((d) => d.getTime() <= Date.now(), "date is in the future");

const LegacyProject = z.object({
  public_id: PublicId,
  project_name: z.string().trim().min(1).max(255),
  api_key: z.string().regex(/^vygr_[0-9a-fA-F]{32}$/, "api_key must be vygr_ + 32 hex"),
  board_type: z.enum(["ESP32", "ESP8266"]),
  created_at: OldDate,
});

const LegacyUser = z.object({
  public_id: PublicId,
  google_id: z.string().regex(/^\d{10,32}$/).nullable(),
  username: z.string().trim().min(1).max(255),
  email: z.email().transform((e) => e.trim().toLowerCase()),
  picture_url: z.url().nullable(),
  created_at: OldDate,
  projects: z.array(LegacyProject).max(20),
});

const LegacyFile = z.object({
  // a typo'd file should fail loudly, not import half a database....
  users: z.array(LegacyUser).min(1).max(50),
  // emails that must never be imported, checked again here as a second lock....
  exclude_emails: z.array(z.email()).default([]),
});

type Plan = { action: "insert" | "skip" | "link"; what: string };

function fail(message: string): never {
  throw new Error(`STOPPED: ${message}`);
}

function assertNoDuplicates(values: string[], label: string): void {
  const seen = new Set<string>();
  for (const v of values) {
    const key = v.toLowerCase();
    if (seen.has(key)) fail(`duplicate ${label} in the file: ${v}`);
    seen.add(key);
  }
}

async function run(file: string, apply: boolean): Promise<void> {
  const parsed = LegacyFile.safeParse(JSON.parse(await fs.readFile(file, "utf8")));
  if (!parsed.success) fail(`the file is invalid\n${z.prettifyError(parsed.error)}`);
  const { users, exclude_emails } = parsed.data;

  const excluded = new Set(exclude_emails.map((e) => e.toLowerCase()));
  for (const u of users) {
    if (excluded.has(u.email)) fail(`${u.email} is on the exclude list`);
  }
  const projects = users.flatMap((u) => u.projects);
  assertNoDuplicates(users.map((u) => u.email), "email");
  assertNoDuplicates(users.map((u) => u.public_id), "user public_id");
  assertNoDuplicates(projects.map((p) => p.public_id), "project public_id");
  assertNoDuplicates(projects.map((p) => p.api_key), "api_key");

  const plan: Plan[] = [];
  const added = { users: [] as number[], projects: [] as number[] };
  const now = new Date();

  const usersBefore = await User.count({ paranoid: false });
  const projectsBefore = await Project.count({ paranoid: false });

  // everything in one transaction, a dry run is the same work rolled back at the end....
  const tx = await db.transaction({ isolationLevel: Transaction.ISOLATION_LEVELS.SERIALIZABLE });
  try {
    for (const u of users) {
      // deleted rows still hold their unique values, so look at those too....
      const byEmail = await User.findOne({ where: { email: u.email }, paranoid: false, transaction: tx });
      const byPublicId = await User.findOne({ where: { public_id: u.public_id }, paranoid: false, transaction: tx });

      let userId: number;
      if (byEmail?.getDataValue("deleted_at")) {
        fail(`${u.email} exists but is deleted, restore or purge it by hand first`);
      } else if (byEmail && byEmail.getPublicId() === u.public_id) {
        userId = byEmail.getId();
        plan.push({ action: "skip", what: `user ${u.email} (already imported)` });
      } else if (byEmail) {
        // they signed up again after the move, keep that account and give it the old projects....
        userId = byEmail.getId();
        plan.push({ action: "link", what: `user ${u.email} exists as #${userId}, projects go to it` });
      } else if (byPublicId) {
        fail(`user public_id ${u.public_id} is taken by ${byPublicId.getEmail()}`);
      } else {
        const created = await User.create(
          {
            public_id: u.public_id,
            google_id: u.google_id ?? undefined,
            username: u.username,
            email: u.email,
            picture_url: u.picture_url ?? undefined,
            is_revoked: false,
            created_at: u.created_at,
          } as never,
          { transaction: tx },
        );
        userId = created.getId();
        added.users.push(userId);
        plan.push({ action: "insert", what: `user ${u.email} as #${userId}` });
      }

      for (const p of u.projects) {
        const byProjectId = await Project.findOne({ where: { public_id: p.public_id }, paranoid: false, transaction: tx });
        const byKey = await Project.findOne({ where: { api_key: p.api_key }, paranoid: false, transaction: tx });

        if (byProjectId) {
          if (byProjectId.getUserForeignKey() !== userId || byProjectId.getApiKey() !== p.api_key) {
            fail(`project ${p.public_id} already exists with another owner or key`);
          }
          plan.push({ action: "skip", what: `project "${p.project_name}" (already imported)` });
          continue;
        }
        if (byKey) fail(`api key of "${p.project_name}" is already used by project ${byKey.getPublicId()}`);

        const created = await Project.create(
          {
            public_id: p.public_id,
            user_id_fk: userId,
            project_name: p.project_name,
            api_key: p.api_key,
            board_type: p.board_type,
            is_suspended: false,
            // counted from today, so the dormant cleanup gives them the same time as a new project....
            last_activity: now,
            created_at: p.created_at,
          } as never,
          { transaction: tx },
        );
        added.projects.push(created.getId());
        plan.push({ action: "insert", what: `project "${p.project_name}" as #${created.getId()} for user #${userId}` });
      }
    }

    // the counts must move by exactly what we inserted, nothing more....
    const usersAfter = await User.count({ paranoid: false, transaction: tx });
    const projectsAfter = await Project.count({ paranoid: false, transaction: tx });
    if (usersAfter - usersBefore !== added.users.length) fail("user count changed unexpectedly");
    if (projectsAfter - projectsBefore !== added.projects.length) fail("project count changed unexpectedly");

    if (apply) await tx.commit();
    else await tx.rollback();
  } catch (error) {
    await tx.rollback().catch(() => undefined);
    throw error;
  }

  console.log(apply ? "\nAPPLIED" : "\nDRY RUN, nothing was written (add --apply to write)");
  for (const step of plan) console.log(`  ${step.action.padEnd(6)} ${step.what}`);
  console.log(`  users ${usersBefore} -> ${usersBefore + added.users.length}, projects ${projectsBefore} -> ${projectsBefore + added.projects.length}`);

  if (apply && (added.users.length || added.projects.length)) {
    const lines = ["-- undo for import.legacy.users.ts, deletes only the rows that run added....", "START TRANSACTION;"];
    if (added.projects.length) lines.push(`DELETE FROM projects WHERE id IN (${added.projects.join(",")});`);
    if (added.users.length) lines.push(`DELETE FROM users WHERE id IN (${added.users.join(",")});`);
    lines.push("COMMIT;", "");
    await fs.writeFile(`${file}.revert.sql`, lines.join("\n"), { mode: 0o600 });
    console.log(`  undo file: ${file}.revert.sql`);
  }
}

const args = process.argv.slice(2);
const file = args.find((a) => !a.startsWith("--"));
if (!file) {
  console.error("usage: import.legacy.users.ts <file.json> [--apply]");
  process.exit(2);
}

try {
  await run(file, args.includes("--apply"));
  await db.close();
} catch (error) {
  console.error((error as Error).message);
  await db.close().catch(() => undefined);
  process.exit(1);
}
