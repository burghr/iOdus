// The compatibility service of iOdus. It stores no account data and no IP address.
//   POST /reports       a player's score for a game with one runtime
//   GET  /summary.json  the scores of each game and runtime, which the cron trigger makes

const maxBody = 8192;

interface Report {
  productId: string;
  installId: string;
  score: number;
  runtime: string;
  iodusVersion: string;
  recipeVersion: number | null;
  macChip: string | null;
  macos: string | null;
  notes: string | null;
}

/** The report, or the name of the first field that is not valid. */
export function parseReport(value: unknown): Report | string {
  if (typeof value !== "object" || value === null || Array.isArray(value)) return "body";
  const body = value as Record<string, unknown>;
  const matches = (key: string, pattern: RegExp) => typeof body[key] === "string" && pattern.test(body[key]);
  const optionalText = (key: string, max: number) =>
    body[key] == null || (typeof body[key] === "string" && body[key].length <= max);

  if (!matches("productId", /^[A-Z0-9]{12}$/i)) return "productId";
  if (!matches("installId", /^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i)) return "installId";
  if (!Number.isInteger(body.score) || (body.score as number) < 1 || (body.score as number) > 5) return "score";
  if (!matches("runtime", /^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$/)) return "runtime";
  if (!matches("iodusVersion", /^\d{1,4}(\.\d{1,4}){1,2}$/)) return "iodusVersion";
  if (body.recipeVersion != null && !(Number.isSafeInteger(body.recipeVersion) && (body.recipeVersion as number) >= 0)) {
    return "recipeVersion";
  }
  if (!optionalText("macChip", 64)) return "macChip";
  if (!optionalText("macos", 32)) return "macos";
  if (!optionalText("notes", 1000)) return "notes";

  const text = (key: string) => (body[key] as string | null | undefined)?.trim() || null;
  return {
    productId: (body.productId as string).toUpperCase(),
    installId: (body.installId as string).toLowerCase(),
    score: body.score as number,
    runtime: body.runtime as string,
    iodusVersion: body.iodusVersion as string,
    recipeVersion: (body.recipeVersion as number | null | undefined) ?? null,
    macChip: text("macChip"),
    macos: text("macos"),
    notes: text("notes"),
  };
}

/** The body as text, or null when it is longer than `maxBody`. */
async function readBody(request: Request): Promise<string | null> {
  if (!request.body) return "";
  const chunks: Uint8Array[] = [];
  let size = 0;
  for await (const chunk of request.body as ReadableStream<Uint8Array>) {
    size += chunk.byteLength;
    if (size > maxBody) return null;
    chunks.push(chunk);
  }
  return new Blob(chunks).text();
}

/** The parts of a secret that is a list with commas. */
const list = (text: string | undefined) => (text ?? "").split(",").map((part) => part.trim()).filter(Boolean);

const fail = (status: number, error: string) => Response.json({ error }, { status });

async function postReport(request: Request, env: Env): Promise<Response> {
  // A list with commas, so that a release with a new key does not block older versions.
  const keys = list(env.REPORT_KEY);
  if (!keys.includes(request.headers.get("X-Report-Key") ?? "")) return fail(403, "key");

  const ip = request.headers.get("CF-Connecting-IP") ?? "unknown";
  if (!(await env.REPORT_LIMIT.limit({ key: ip })).success) return fail(429, "rate limit");

  const body = await readBody(request);
  if (body === null) return fail(413, "body");
  let json: unknown;
  try {
    json = JSON.parse(body);
  } catch {
    return fail(400, "body");
  }
  const report = parseReport(json);
  if (typeof report === "string") return fail(400, report);

  // A report that replaces one that was not approved also waits for a review.
  const status = /https?:|www\./i.test(report.notes ?? "") ? "pending" : "approved";
  await env.DB.prepare(
    `INSERT INTO reports (product_id, install_id, score, runtime, iodus_version, recipe_version, mac_chip, macos, notes, status)
     VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
     ON CONFLICT (product_id, install_id, runtime) DO UPDATE SET
       score = excluded.score, iodus_version = excluded.iodus_version,
       recipe_version = excluded.recipe_version, mac_chip = excluded.mac_chip, macos = excluded.macos,
       notes = excluded.notes, created_at = excluded.created_at,
       status = CASE WHEN reports.status = 'approved' THEN excluded.status ELSE 'pending' END`,
  ).bind(
    report.productId, report.installId, report.score, report.runtime, report.iodusVersion,
    report.recipeVersion, report.macChip, report.macos, report.notes, status,
  ).run();
  return Response.json({ ok: true }, { status: 201 });
}

interface Score {
  score: number;
  count: number;
  newestVersion: string;
}

/** The reports in two groups. Only when OWN_INSTALLS is set. */
interface Split {
  own?: Score; // From the Macs of the iOdus developer
  players?: Score & { scores: PlayerScore[] }; // From all other Macs
}

/** One score of one player, without an ID. It shows if a score is older than a fix. */
interface PlayerScore {
  score: number;
  runtime: string;
  version: string;
}

/** One report with the specifications of the Mac. No ID, no time and no notes of the player. */
interface PublicReport extends PlayerScore {
  own: boolean;
  chip: string | null;
  macos: string | null;
}

/** For the game, each Mac counts one time, with its best score on any runtime. */
interface GameScore extends Split {
  reports?: PublicReport[]; // Only when OWN_INSTALLS is set
  runtimes: Record<string, Score & Split>;
}

interface Row {
  product_id: string;
  install_id: string;
  runtime: string;
  score: number;
  iodus_version: string;
  mac_chip: string | null;
  macos: string | null;
}

function compareVersions(a: string, b: string): number {
  const [x, y] = [a, b].map((version) => version.split(".").map(Number));
  for (let i = 0; i < 3; i++) {
    const difference = (x[i] ?? 0) - (y[i] ?? 0);
    if (difference) return difference;
  }
  return 0;
}

function aggregate(rows: Row[]): Score {
  const scores = rows.map((row) => row.score).sort((a, b) => a - b);
  const middle = scores.length >> 1;
  return {
    score: scores.length % 2 ? scores[middle] : (scores[middle - 1] + scores[middle]) / 2,
    count: rows.length,
    newestVersion: rows.map((row) => row.iodus_version).sort(compareVersions).at(-1)!,
  };
}

/** One row for each Mac: its best score, and for the same score the newest version. */
function bestOfEach(rows: Row[]): Row[] {
  return [...Map.groupBy(rows, (row) => row.install_id).values()].map((group) =>
    group.reduce((best, row) =>
      (row.score - best.score || compareVersions(row.iodus_version, best.iodus_version)) > 0 ? row : best));
}

export function summarize(rows: Row[], ownInstalls: string[] = []) {
  const split = (group: Row[]): Split => {
    if (ownInstalls.length === 0) return {};
    const own = group.filter((row) => ownInstalls.includes(row.install_id));
    const players = group.filter((row) => !ownInstalls.includes(row.install_id));
    const scores = players.map((row) => ({ score: row.score, runtime: row.runtime, version: row.iodus_version }));
    return {
      ...(own.length && { own: aggregate(own) }),
      ...(players.length && { players: { ...aggregate(players), scores } }),
    };
  };
  const games: Record<string, GameScore> = {};
  for (const [id, reports] of Map.groupBy(rows, (row) => row.product_id)) {
    const runtimes = [...Map.groupBy(reports, (row) => row.runtime)]
      .map(([name, group]) => [name, { ...aggregate(group), ...split(group) }]);
    games[id] = { ...split(bestOfEach(reports)), runtimes: Object.fromEntries(runtimes) };
    if (ownInstalls.length) {
      games[id].reports = reports.map((row) => ({
        own: ownInstalls.includes(row.install_id), score: row.score, runtime: row.runtime,
        version: row.iodus_version, chip: row.mac_chip, macos: row.macos,
      }));
    }
  }
  return games;
}

async function updateSummary(env: Env): Promise<void> {
  const { results } = await env.DB.prepare(
    "SELECT product_id, install_id, runtime, score, iodus_version, mac_chip, macos FROM reports WHERE status = 'approved' ORDER BY product_id, runtime",
  ).all<Row>();
  const games = summarize(results, list((env as { OWN_INSTALLS?: string }).OWN_INSTALLS).map((id) => id.toLowerCase()));
  const json = JSON.stringify({ schema: 1, generatedAt: new Date().toISOString(), games });
  await env.DB.prepare("INSERT INTO summary (id, json) VALUES (1, ?) ON CONFLICT (id) DO UPDATE SET json = excluded.json")
    .bind(json).run();
}

async function getSummary(env: Env): Promise<Response> {
  const json = await env.DB.prepare("SELECT json FROM summary WHERE id = 1").first<string>("json");
  return new Response(json ?? JSON.stringify({ schema: 1, generatedAt: null, games: {} }), {
    headers: { "Content-Type": "application/json", "Cache-Control": "public, max-age=1800" },
  });
}

export default {
  async fetch(request, env) {
    const { pathname } = new URL(request.url);
    if (pathname === "/reports") return request.method === "POST" ? postReport(request, env) : fail(405, "method");
    if (pathname === "/summary.json") return request.method === "GET" ? getSummary(env) : fail(405, "method");
    return fail(404, "path");
  },
  async scheduled(_controller, env) {
    await updateSummary(env);
  },
} satisfies ExportedHandler<Env>;
