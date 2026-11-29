'use strict';
const test = require('node:test');
const assert = require('node:assert');
const os = require('node:os');
const fs = require('node:fs');
const path = require('node:path');
const { createServer } = require('./server');

const ID = 'a'.repeat(32), ID2 = 'b'.repeat(32);
const TOKEN = 't'.repeat(40);
const BLOB = Buffer.from('bloc chiffré factice 0123456789').toString('base64');

async function withServer(opts, fn) {
  const dataDir = fs.mkdtempSync(path.join(os.tmpdir(), 'sillage-'));
  const server = createServer({ dataDir, ...opts });
  await new Promise((r) => server.listen(0, '127.0.0.1', r));
  const base = `http://127.0.0.1:${server.address().port}`;
  try { await fn(base, dataDir); } finally { server.close(); fs.rmSync(dataDir, { recursive: true, force: true }); }
}
const call = (base, p, { method = 'GET', token = TOKEN, body } = {}) =>
  fetch(base + p, { method, headers: { ...(token ? { Authorization: `Bearer ${token}` } : {}), 'Content-Type': 'application/json' }, body: body && JSON.stringify(body) });

test('push, pull, curseur', async () => {
  await withServer({}, async (base) => {
    let r = await call(base, `/v1/vaults/${ID}/log`, { method: 'POST', body: { blob: BLOB } });
    assert.equal(r.status, 200); assert.deepEqual(await r.json(), { seq: 1 });
    await call(base, `/v1/vaults/${ID}/log`, { method: 'POST', body: { blob: BLOB } });
    r = await call(base, `/v1/vaults/${ID}/log?after=1`);
    const j = await r.json();
    assert.equal(j.latest, 2); assert.equal(j.items.length, 1); assert.equal(j.items[0].seq, 2);
  });
});

test('mauvais jeton refusé, sans jeton refusé', async () => {
  await withServer({}, async (base) => {
    await call(base, `/v1/vaults/${ID}/log`, { method: 'POST', body: { blob: BLOB } });
    assert.equal((await call(base, `/v1/vaults/${ID}/log`, { token: 'x'.repeat(40) })).status, 401);
    assert.equal((await call(base, `/v1/vaults/${ID}/log`, { token: null })).status, 401);
  });
});

test('le contenu est persisté et rechargé après redémarrage', async () => {
  const dataDir = fs.mkdtempSync(path.join(os.tmpdir(), 'sillage-'));
  let s = createServer({ dataDir }); await new Promise((r) => s.listen(0, '127.0.0.1', r));
  await call(`http://127.0.0.1:${s.address().port}`, `/v1/vaults/${ID}/log`, { method: 'POST', body: { blob: BLOB } });
  s.close();
  s = createServer({ dataDir }); await new Promise((r) => s.listen(0, '127.0.0.1', r));
  const j = await (await call(`http://127.0.0.1:${s.address().port}`, `/v1/vaults/${ID}/log`)).json();
  assert.equal(j.latest, 1);
  s.close(); fs.rmSync(dataDir, { recursive: true, force: true });
});

test('blocs invalides, taille et identifiants refusés', async () => {
  await withServer({}, async (base) => {
    assert.equal((await call(base, `/v1/vaults/${ID}/log`, { method: 'POST', body: { blob: 'pas du base64 !' } })).status, 400);
    assert.equal((await call(base, `/v1/vaults/${ID}/log`, { method: 'POST', body: { blob: 'A'.repeat(2 * 1024 * 1024) } }).catch(() => ({ status: 413 }))).status, 413);
    assert.equal((await call(base, `/v1/vaults/../etc/log`)).status, 404);
    assert.equal((await call(base, `/v1/vaults/${'Z'.repeat(32)}/log`)).status, 404);
  });
});

test('nombre de coffres limité', async () => {
  await withServer({ maxVaults: 1 }, async (base) => {
    assert.equal((await call(base, `/v1/vaults/${ID}/log`)).status, 200);
    assert.equal((await call(base, `/v1/vaults/${ID2}/log`)).status, 507);
  });
});

test('suppression du coffre', async () => {
  await withServer({}, async (base, dir) => {
    await call(base, `/v1/vaults/${ID}/log`, { method: 'POST', body: { blob: BLOB } });
    assert.equal((await call(base, `/v1/vaults/${ID}/`, { method: 'DELETE', token: 'x'.repeat(40) })).status, 401);
    assert.equal((await call(base, `/v1/vaults/${ID}/`, { method: 'DELETE' })).status, 200);
    assert.equal(fs.existsSync(path.join(dir, ID)), false);
  });
});

test('santé', async () => {
  await withServer({}, async (base) => assert.equal((await fetch(base + '/health')).status, 200));
});
