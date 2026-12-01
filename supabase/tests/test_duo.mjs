// Tests « Notre Avent » (calendrier à deux).  node supabase/tests/test_duo.mjs
import { PGlite } from "@electric-sql/pglite";
import { pgcrypto } from "@electric-sql/pglite/contrib/pgcrypto";
import fs from "node:fs";
import path from "node:path";
import assert from "node:assert/strict";

const dir = path.dirname(new URL(import.meta.url).pathname);
const db = new PGlite({ extensions: { pgcrypto } });
await db.exec(fs.readFileSync(path.join(dir, "stub_supabase.sql"), "utf8"));
for (const f of fs.readdirSync(path.join(dir, "../migrations")).sort())
  await db.exec(fs.readFileSync(path.join(dir, "../migrations", f), "utf8"));

let failures = 0;
async function test(name, fn) {
  try { await fn(); console.log("  ✓", name); }
  catch (e) { failures++; console.log("  ✗", name, "\n     ", e.message); }
  finally { await db.exec("reset role"); }
}
const q = async (sql, p) => (await db.query(sql, p)).rows;
const one = async (sql, p) => (await q(sql, p))[0];
async function as(uid, role = "authenticated") {
  await db.exec("reset role");
  await db.query("select set_config('request.jwt.claim.sub', $1, false)", [uid || ""]);
  await db.exec(`set role ${role}`);
}
const today = (await one("select public.paris_today()::text t")).t;
const addDays = (d, n) => new Date(Date.parse(d + "T12:00:00Z") + n * 864e5).toISOString().slice(0, 10);
const yest = addDays(today, -1), tom = addDays(today, 1), after = addDays(today, 2);

// Edmond a déjà un compte (site Cadeaux de Noël)
const fam = await one("insert into families (name) values ('F') returning invite_code");
const mailE = (await one("select public.create_account($1, 'Edmond', 'secret1') m", [fam.invite_code])).m;
const E = (await one("select id from auth.users where email = $1", [mailE])).id;
let duo, code, L;

await test("Edmond crée le calendrier (il commence aujourd'hui)", async () => {
  await as(E);
  duo = (await one("select public.duo_create('Notre Avent', $1, $2, null) id", [today, addDays(today, 23)])).id;
  const m = (await one("select public.duo_mine() j")).j;
  assert.equal(m.me.name, "Edmond"); assert.equal(m.partner, null); assert.ok(m.invite);
  assert.equal(m.days.length, 24); assert.equal(m.days[0].mine, true); assert.equal(m.days[1].mine, false);
  code = m.invite;
});
await test("elle s'inscrit avec le lien", async () => {
  await as(null, "anon");
  const info = (await one("select public.duo_invite_info($1) j", [code])).j;
  assert.equal(info.from, "Edmond");
  const mail = (await one("select public.duo_signup($1, 'Léa', 'secret2') m", [code])).m;
  await db.exec("reset role");
  L = (await one("select user_id from public.accounts where email = $1", [mail])).user_id;
  await as(null, "anon");
  await assert.rejects(q("select public.duo_signup($1, 'Zoé', 'secret3')", [code]), /deux personnes/);
  await as(E);
  assert.equal((await one("select public.duo_mine() j")).j.partner.name, "Léa");
});
await test("chacun ne prépare que ses jours", async () => {
  await as(E);
  await q("select public.duo_save($1, $2, '', 'Je t''aime', 'Dieu est amour', '1 Jean 4:8')", [duo, today]);
  await assert.rejects(q("select public.duo_save($1, $2, '', 'x', '', '')", [duo, tom]), /à l'autre/);
  await q("select public.duo_save($1, $2, '', 'En avance', '', '')", [duo, after]);   // son prochain jour
  await as(L);
  await q("select public.duo_save($1, $2, '', 'Pour demain', '', '')", [duo, tom]);
});
await test("le cadeau du jour est visible, celui d'après-demain reste secret", async () => {
  await as(L);
  const days = (await one("select public.duo_mine() j")).j.days;
  const d0 = days.find((d) => d.day === today), d2 = days.find((d) => d.day === after);
  assert.equal(d0.gift.message, "Je t'aime");
  assert.equal(d2.gift, null); assert.equal(d2.ready, false);
  await as(E);
  const dE = (await one("select public.duo_mine() j")).j.days;
  assert.equal(dE.find((d) => d.day === tom).gift, null);           // son cadeau à elle : demain
  assert.equal(dE.find((d) => d.day === after).gift.message, "En avance");
});
await test("ouverture : seule la destinataire marque le cadeau ouvert", async () => {
  await as(E); await q("select public.duo_open($1, $2)", [duo, today]);
  await db.exec("reset role");
  assert.equal((await one("select opened_at from public.duo_gifts where day = $1", [today])).opened_at, null);
  await as(L); await q("select public.duo_open($1, $2)", [duo, today]);
  await as(E);
  assert.ok((await one("select public.duo_mine() j")).j.days[0].gift.opened_at);
});
await test("photos : droits d'envoi et de lecture", async () => {
  await as(E);
  const p = (d) => `${duo}/${d}/11111111-2222-4333-8444-555555555555.jpg`;
  assert.equal((await one("select public.duo_file_ok($1, true) ok", [p(today)])).ok, true);
  assert.equal((await one("select public.duo_file_ok($1, true) ok", [p(tom)])).ok, false);
  await as(L);
  assert.equal((await one("select public.duo_file_ok($1, false) ok", [p(today)])).ok, true);
  assert.equal((await one("select public.duo_file_ok($1, false) ok", [p(after)])).ok, false);
  await db.exec("reset role");
  const stranger = (await one("select public.create_account($1, 'Intrus', 'secret9') m", [fam.invite_code])).m;
  await as((await one("select user_id from public.accounts where email = $1", [stranger])).user_id);
  assert.equal((await one("select public.duo_file_ok($1, false) ok", [p(today)])).ok, false);
  assert.equal((await one("select public.duo_mine() j")).j, null);
});
await test("pas d'accès direct aux tables", async () => {
  await as(L);
  await assert.rejects(q("select * from public.duo_gifts"));
});
console.log(failures ? `\n${failures} échec(s)` : "\nTout est bon.");
process.exit(failures ? 1 : 0);
