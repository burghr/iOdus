import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { after, before, beforeEach, test } from "node:test";
import { getPlatformProxy } from "wrangler";
import worker, { parseReport } from "../src/index.ts";

// A local D1 database in memory. These tests do not connect to Cloudflare.
const root = new URL("../", import.meta.url);
let proxy: Awaited<ReturnType<typeof getPlatformProxy<any>>>;
let env: any;
let allowed = true;

const report = {
  productId: "9PJGM0T0827V", installId: "11111111-1111-4111-8111-111111111111", score: 4,
  runtime: "crossover-26.3-d3dm4", iodusVersion: "0.1.9",
};
const install = (n: number) => `${String(n).repeat(8)}-1111-4111-8111-111111111111`;

function send(body: unknown, key = "new-key") {
  return (worker as any).fetch(new Request("https://test/reports", {
    method: "POST", headers: { "X-Report-Key": key }, body: typeof body === "string" ? body : JSON.stringify(body),
  }), env);
}
async function summary() {
  await (worker as any).scheduled({}, env);
  return (await (worker as any).fetch(new Request("https://test/summary.json"), env)).json();
}
const rows = async () => (await env.DB.prepare("SELECT * FROM reports").all()).results;

before(async () => {
  proxy = await getPlatformProxy({ configPath: new URL("wrangler.toml", root).pathname, persist: false, remoteBindings: false });
  env = { DB: proxy.env.DB, REPORT_KEY: "old-key, new-key", REPORT_LIMIT: { limit: async () => ({ success: allowed }) } };
  const sql = readFileSync(new URL("schema.sql", root), "utf8").replace(/--.*$/gm, "");
  await env.DB.batch(sql.split(";").filter((s) => s.trim()).map((s) => env.DB.prepare(s)));
});
beforeEach(async () => {
  allowed = true;
  await env.DB.batch([env.DB.prepare("DELETE FROM reports"), env.DB.prepare("DELETE FROM summary")]);
});
after(() => proxy?.dispose());

test("the summary is empty before the first cron run", async () => {
  const response = await (worker as any).fetch(new Request("https://test/summary.json"), env);
  assert.deepEqual(await response.json(), { schema: 1, generatedAt: null, games: {} });
});

test("a key from the list is necessary", async () => {
  assert.equal((await send(report, "wrong")).status, 403);
  assert.equal((await send(report, "")).status, 403);
  assert.equal((await send(report, "old-key")).status, 201);
  const noKey = { ...env, REPORT_KEY: undefined };
  const request = new Request("https://test/reports", { method: "POST", body: "{}" });
  assert.equal((await (worker as any).fetch(request, noKey)).status, 403);
});

test("the rate limit stops a report", async () => {
  allowed = false;
  assert.equal((await send(report)).status, 429);
  assert.equal((await rows()).length, 0);
});

test("bad fields and bodies are refused", async () => {
  const bad = {
    productId: "short", installId: "me", score: 6, runtime: "../x", iodusVersion: "new",
    recipeVersion: -1, macChip: 5, macos: "x".repeat(33), notes: "x".repeat(1001),
  };
  for (const [key, value] of Object.entries(bad)) assert.equal(parseReport({ ...report, [key]: value }), key);
  assert.equal(parseReport({ ...report, score: 2.5 }), "score");
  assert.equal((await send("{")).status, 400);
  assert.equal((await send("null")).status, 400);
  assert.equal((await send("x".repeat(9000))).status, 413);
  assert.equal((await rows()).length, 0);
});

test("a new report replaces the old one of the same install and runtime", async () => {
  await send(report);
  await send({ ...report, score: 2, productId: report.productId.toLowerCase() });
  const all = await rows();
  assert.equal(all.length, 1);
  assert.equal(all[0].score, 2);
});

test("an install can report each runtime of a game", async () => {
  await send(report);
  await send({ ...report, runtime: "fex", score: 1 });
  assert.equal((await rows()).length, 2);
  const { runtimes } = (await summary()).games[report.productId];
  assert.equal(runtimes[report.runtime].score, 4);
  assert.equal(runtimes.fex.score, 1);
});

test("a report with a link waits, and a new report does not skip the review", async () => {
  await send({ ...report, notes: "See https://example.com" });
  assert.equal((await rows())[0].status, "pending");
  await send(report);
  assert.equal((await rows())[0].status, "pending");
  await env.DB.prepare("UPDATE reports SET status = 'rejected'").run();
  await send(report);
  assert.equal((await rows())[0].status, "pending");
  assert.deepEqual((await summary()).games, {});
});

test("the summary has, for each runtime, the median, the count and the newest version", async () => {
  await send({ ...report, installId: install(1), score: 5, iodusVersion: "0.1.9" });
  await send({ ...report, installId: install(2), score: 4, iodusVersion: "0.1.10" });
  await send({ ...report, installId: install(3), score: 1, runtime: "fex" });
  const result = await summary();
  assert.deepEqual(result.games, {
    [report.productId]: {
      runtimes: {
        "crossover-26.3-d3dm4": { score: 4.5, count: 2, newestVersion: "0.1.10" },
        fex: { score: 1, count: 1, newestVersion: "0.1.9" },
      },
    },
  });
  assert.doesNotMatch(JSON.stringify(result), /1111-4111/);
});

test("the summary separates the developer's Macs from the players", async () => {
  await send({ ...report, installId: install(1), score: 5, iodusVersion: "0.1.23" });
  await send({ ...report, installId: install(2), score: 2 });
  await send({ ...report, installId: install(3), score: 1 });
  await send({ ...report, installId: install(1), score: 4, runtime: "fex" });
  await send({ ...report, installId: install(2), score: 3, runtime: "gptk" });
  const before = env;
  env = { ...env, OWN_INSTALLS: ` ${install(1).toUpperCase()}, ` };
  const result = await summary();
  env = before;
  assert.deepEqual(result.games[report.productId].runtimes, {
    // The total stays, because the app reads it.
    "crossover-26.3-d3dm4": {
      score: 2, count: 3, newestVersion: "0.1.23",
      own: { score: 5, count: 1, newestVersion: "0.1.23" },
      players: {
        score: 1.5, count: 2, newestVersion: "0.1.9",
        scores: [2, 1].map((score) => ({ score, runtime: "crossover-26.3-d3dm4", version: "0.1.9" })),
      },
    },
    fex: { score: 4, count: 1, newestVersion: "0.1.9", own: { score: 4, count: 1, newestVersion: "0.1.9" } },
    gptk: { score: 3, count: 1, newestVersion: "0.1.9", players: {
      score: 3, count: 1, newestVersion: "0.1.9", scores: [{ score: 3, runtime: "gptk", version: "0.1.9" }],
    } },
  });
  assert.doesNotMatch(JSON.stringify(result), /1111-4111/);
});

test("for the game, each Mac counts one time with its best score", async () => {
  // One player tries three runtimes, another player tries one.
  await send({ ...report, installId: install(2), score: 1, runtime: "gptk", iodusVersion: "0.1.23" });
  await send({ ...report, installId: install(2), score: 4, runtime: "fex", iodusVersion: "0.1.9" });
  await send({ ...report, installId: install(2), score: 4, iodusVersion: "0.1.10" });
  await send({ ...report, installId: install(3), score: 1, iodusVersion: "0.1.9" });
  await send({ ...report, installId: install(1), score: 2, runtime: "gptk" });
  await send({ ...report, installId: install(1), score: 5, runtime: "fex" });
  const before = env;
  env = { ...env, OWN_INSTALLS: install(1) };
  const game = (await summary()).games[report.productId];
  env = before;
  assert.deepEqual(game.own, { score: 5, count: 1, newestVersion: "0.1.9" });
  assert.deepEqual(game.players, {
    score: 2.5, count: 2, newestVersion: "0.1.10",
    scores: [
      { score: 4, runtime: "crossover-26.3-d3dm4", version: "0.1.10" },
      { score: 1, runtime: "crossover-26.3-d3dm4", version: "0.1.9" },
    ],
  });
  assert.equal(game.runtimes.gptk.players.score, 1);
});

test("the summary shows the Mac of each report, without an ID or the notes", async () => {
  await send({ ...report, installId: install(1), score: 5, macChip: "Apple M5 Pro", macos: "27.2.0" });
  await send({ ...report, installId: install(2), score: 3, macChip: "Apple M4", macos: "26.6.2", notes: "private words" });
  await send({ ...report, installId: install(3), score: 1 });
  const before = env;
  assert.equal((await summary()).games[report.productId].reports, undefined);
  env = { ...env, OWN_INSTALLS: install(1) };
  const result = await summary();
  env = before;
  const same = { runtime: "crossover-26.3-d3dm4", version: "0.1.9" };
  assert.deepEqual(result.games[report.productId].reports, [
    { own: true, score: 5, ...same, chip: "Apple M5 Pro", macos: "27.2.0" },
    { own: false, score: 3, ...same, chip: "Apple M4", macos: "26.6.2" },
    { own: false, score: 1, ...same, chip: null, macos: null },
  ]);
  assert.doesNotMatch(JSON.stringify(result), /1111-4111|private words/);
});
