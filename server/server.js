'use strict';
// Serveur de synchronisation Sillage : un journal de blocs chiffrés, rien d'autre.
// Il ne connaît ni les titres, ni les horaires, ni les catégories : seulement un identifiant de coffre,
// l'empreinte d'un jeton d'accès et des blocs opaques (chiffrés sur les appareils, AES-256-GCM).
// Aucune dépendance : uniquement les modules fournis avec Node.

const http = require('node:http');
const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');

const ID_RE = /^[0-9a-f]{32}$/;
const MAX_BODY = 1024 * 1024;          // 1 Mo par bloc
const MAX_VAULT_BYTES = 64 * 1024 * 1024;

function createServer({ dataDir, maxVaults = 10 } = {}) {
  fs.mkdirSync(dataDir, { recursive: true, mode: 0o700 });
  const vaults = new Map(); // id -> { tokenHash, items: [blob], bytes }

  const dir = (id) => path.join(dataDir, id);
  const sha = (s) => crypto.createHash('sha256').update(s).digest();

  function load(id) {
    if (vaults.has(id)) return vaults.get(id);
    const d = dir(id);
    if (!fs.existsSync(path.join(d, 'token'))) return null;
    const tokenHash = fs.readFileSync(path.join(d, 'token'));
    const logFile = path.join(d, 'log.jsonl');
    const items = fs.existsSync(logFile)
      ? fs.readFileSync(logFile, 'utf8').split('\n').filter(Boolean).map((l) => JSON.parse(l))
      : [];
    const v = { tokenHash, items, bytes: items.reduce((n, b) => n + b.length, 0) };
    vaults.set(id, v);
    return v;
  }

  function create(id, tokenHash) {
    const count = fs.readdirSync(dataDir).filter((n) => ID_RE.test(n)).length;
    if (count >= maxVaults) return null;
    fs.mkdirSync(dir(id), { recursive: true, mode: 0o700 });
    fs.writeFileSync(path.join(dir(id), 'token'), tokenHash, { mode: 0o600 });
    const v = { tokenHash, items: [], bytes: 0 };
    vaults.set(id, v);
    return v;
  }

  function send(res, code, obj) {
    const body = JSON.stringify(obj);
    res.writeHead(code, { 'Content-Type': 'application/json', 'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff' });
    res.end(body);
  }

  function readBody(req) {
    return new Promise((resolve, reject) => {
      let size = 0; const chunks = [];
      req.on('data', (c) => { size += c.length; if (size > MAX_BODY) { reject(Object.assign(new Error('too large'), { code: 413 })); req.destroy(); } else chunks.push(c); });
      req.on('end', () => resolve(Buffer.concat(chunks).toString('utf8')));
      req.on('error', reject);
    });
  }

  const server = http.createServer(async (req, res) => {
    try {
      const url = new URL(req.url, 'http://x');
      if (req.method === 'GET' && url.pathname === '/health') return send(res, 200, { ok: true });
      const m = url.pathname.match(/^\/v1\/vaults\/([0-9a-f]{32})\/(log)?$/);
      if (!m) return send(res, 404, { error: 'not found' });
      const id = m[1], isLog = m[2] === 'log';

      const auth = req.headers['authorization'] || '';
      if (!auth.startsWith('Bearer ') || auth.length < 20 || auth.length > 200) return send(res, 401, { error: 'unauthorized' });
      const tokenHash = sha(auth.slice(7));

      let v = load(id);
      if (!v) {
        // Le premier appareil qui se présente crée le coffre : son jeton en devient la clé d'accès.
        if (req.method === 'DELETE') return send(res, 404, { error: 'not found' });
        v = create(id, tokenHash);
        if (!v) return send(res, 507, { error: 'server full' });
      }
      if (!crypto.timingSafeEqual(v.tokenHash, tokenHash)) return send(res, 401, { error: 'unauthorized' });

      if (!isLog && req.method === 'DELETE') {
        vaults.delete(id);
        fs.rmSync(dir(id), { recursive: true, force: true });
        return send(res, 200, { deleted: true });
      }
      if (isLog && req.method === 'GET') {
        const after = Math.max(0, parseInt(url.searchParams.get('after') || '0', 10) || 0);
        const items = [];
        for (let i = after; i < v.items.length && items.length < 500; i++) items.push({ seq: i + 1, blob: v.items[i] });
        return send(res, 200, { items, latest: v.items.length });
      }
      if (isLog && req.method === 'POST') {
        let body;
        try { body = JSON.parse(await readBody(req)); } catch (e) { return send(res, e.code === 413 ? 413 : 400, { error: 'bad body' }); }
        const blob = body && body.blob;
        if (typeof blob !== 'string' || blob.length < 16 || !/^[A-Za-z0-9+/=]+$/.test(blob)) return send(res, 400, { error: 'bad blob' });
        if (v.bytes + blob.length > MAX_VAULT_BYTES) return send(res, 507, { error: 'vault full' });
        fs.appendFileSync(path.join(dir(id), 'log.jsonl'), JSON.stringify(blob) + '\n', { mode: 0o600 });
        v.items.push(blob); v.bytes += blob.length;
        return send(res, 200, { seq: v.items.length });
      }
      return send(res, 405, { error: 'method not allowed' });
    } catch (e) {
      console.error('erreur', e && e.message);
      send(res, 500, { error: 'server error' });
    }
  });
  server.headersTimeout = 10000; server.requestTimeout = 20000;
  return server;
}

module.exports = { createServer };

if (require.main === module) {
  const port = parseInt(process.env.PORT || '7080', 10);
  const s = createServer({ dataDir: process.env.DATA_DIR || '/data', maxVaults: parseInt(process.env.MAX_VAULTS || '10', 10) });
  s.listen(port, process.env.HOST || '0.0.0.0', () => console.log(`sillage-sync à l'écoute sur ${port}`));
}
