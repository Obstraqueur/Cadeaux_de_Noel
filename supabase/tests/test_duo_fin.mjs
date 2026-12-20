// Tests « Notre Avent », fin : défis, 24 raisons, album du 24.  node supabase/tests/test_duo_fin.mjs
import { PGlite } from "@electric-sql/pglite";
import { pgcrypto } from "@electric-sql/pglite/contrib/pgcrypto";
import fs from "node:fs";
import path from "node:path";
import assert from "node:assert/strict";
const dir = path.dirname(new URL(import.meta.url).pathname);
const db = new PGlite({ extensions: { pgcrypto } });
await db.exec(fs.readFileSync(path.join(dir, "stub_supabase.sql"), "utf8"));
for (const f of fs.readdirSync(path.join(dir, "../migrations")).sort()) await db.exec(fs.readFileSync(path.join(dir, "../migrations", f), "utf8"));
let failures = 0;
async function test(n, fn) { try { await fn(); console.log("  ✓", n); } catch (e) { failures++; console.log("  ✗", n, "\n     ", e.message); } finally { await db.exec("reset role"); } }
const q = async (s, p) => (await db.query(s, p)).rows, one = async (s, p) => (await q(s, p))[0];
const anon = () => db.exec("set role anon");
const today = (await one("select public.paris_today()::text t")).t;
const add = (d, n) => new Date(Date.parse(d + "T12:00:00Z") + n * 864e5).toISOString().slice(0, 10);
// le calendrier finit demain (jour 24 = demain), puis aujourd'hui
const duo = (await one("insert into duos (name, start_day, end_day) values ('N', $1, $2) returning id, media_token", [add(today, -3), add(today, 1)]));
const kE = (await one("insert into duo_links (duo_id, slot, name) values ($1, 1, 'E') returning key", [duo.id])).key;
const kL = (await one("insert into duo_links (duo_id, slot, name) values ($1, 2, 'L') returning key", [duo.id])).key;
const page = async (k) => (await one("select public.duo_page($1) j", [k])).j;
await test("défi seul (passage + défi, sans photo)", async () => { await anon();
  // aujourd'hui = start+3 → slot 2
  await q("select public.duo_put($1, $2, '', 'Aimez-vous', 'Jean 13:34', '', '', false, 'Dire merci')", [kL, today]);
  const g = (await page(kE)).days[3].gift; assert.equal(g.challenge, "Dire merci"); assert.equal(g.verse_ref, "Jean 13:34"); });
await test("ancien appel sans défi marche encore", async () => { await anon();
  await q("select public.duo_put($1, $2, 'mot', '', '', '', '', false)", [kE, add(today, -1)]); });
await test("raisons cachées à l'autre avant le 24", async () => { await anon();
  await q("select public.duo_put_reasons($1, $2)", [kE, ["Ton rire", "Ta foi", ""]]);
  const L = await page(kL); assert.equal(L.reasons.theirs, null); assert.equal(L.reasons.theirs_count, 2);
  assert.deepEqual((await page(kE)).reasons.mine, ["Ton rire", "Ta foi", ""]);
  await assert.rejects(q("select public.duo_put_reasons($1, $2)", [kE, Array(25).fill("x")]), /24/); });
await test("le 24 : raisons visibles", async () => {
  await q("update duos set end_day = $1 where id = $2", [today, duo.id]); await anon();
  assert.deepEqual((await page(kL)).reasons.theirs, ["Ton rire", "Ta foi", ""]); });
await test("album : envoi seulement dans le dossier secret", async () => { await anon();
  const ok = `${duo.media_token}/0b6f2f1e-1111-4a2b-9c3d-123456789abc.jpg`;
  await q("insert into storage.objects (bucket_id, name) values ('duo-media', $1)", [ok]);
  await assert.rejects(q("insert into storage.objects (bucket_id, name) values ('duo-media', $1)", ["ffffffffffffffffffffffffffffffff/0b6f2f1e-1111-4a2b-9c3d-123456789abc.jpg"]));
  await q("select public.duo_add_media($1, $2, 'image')", [kE, ok]);
  await assert.rejects(q("select public.duo_add_media($1, $2, 'image')", [kE, "x/y.jpg"]), /invalide/);
  const m = (await page(kL)).media; assert.equal(m.length, 1); assert.equal(m[0].slot, 1);
  await assert.rejects(q("select public.duo_del_media($1, $2)", [kL, m[0].id]), /propres/);
  await q("select public.duo_del_media($1, $2)", [kE, m[0].id]); assert.equal((await page(kE)).media.length, 0); });
console.log(failures ? `\n${failures} échec(s)` : "\nTout est bon."); process.exit(failures ? 1 : 0);
