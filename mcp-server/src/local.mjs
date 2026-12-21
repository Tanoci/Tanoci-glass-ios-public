import { mkdirSync, readFileSync, writeFileSync, existsSync, renameSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { initializeApp } from 'firebase-admin/app';
import { getAuth } from 'firebase-admin/auth';
import { createMcpServer } from './server.mjs';
import { MemoryStore } from './store.mjs';

// Local test server for a PC behind a tunnel (ngrok etc.). Data is kept in mcp-server/.local/store.json,
// so Claude stays connected across restarts. Production uses src/main.mjs on Cloud Run with Firestore.
// Run: PUBLIC_ORIGIN=https://<tunnel host> node src/local.mjs

class FileStore extends MemoryStore {
  constructor(file) {
    super();
    this.file = file;
    if (existsSync(file)) {
      const saved = JSON.parse(readFileSync(file, 'utf8'));
      for (const [name, entries] of Object.entries(saved)) this.collections.set(name, new Map(entries));
    }
  }
  #save() {
    const out = Object.fromEntries([...this.collections].map(([name, col]) => [name, [...col]]));
    // Write a complete copy first, then swap it in, so a crash mid-write never leaves a broken store file.
    const file = fileURLToPath(this.file);
    writeFileSync(file + '.tmp', JSON.stringify(out), { mode: 0o600 });
    renameSync(file + '.tmp', file);
  }
  async transact(fn) { const v = await super.transact(fn); this.#save(); return v; }
  async put(...a) { await super.put(...a); this.#save(); }
  async delete(...a) { await super.delete(...a); this.#save(); }
  async deleteWhere(...a) { await super.deleteWhere(...a); this.#save(); }
}

const origin = process.env.PUBLIC_ORIGIN;
if (!origin) { console.error('Set PUBLIC_ORIGIN to the tunnel https origin.'); process.exit(1); }
const dir = new URL('../.local/', import.meta.url);
mkdirSync(dir, { recursive: true });

// Verifying Firebase ID tokens needs only the project id (Google's public keys), no service account.
initializeApp({ projectId: process.env.FIREBASE_PROJECT ?? 'tanosi-glass' });
const auth = getAuth();
const server = createMcpServer({
  store: new FileStore(new URL('store.json', dir)),
  origin,
  verifyIdToken: async token => (await auth.verifyIdToken(token)).uid,
  // ngrok appends the caller's address as the last X-Forwarded-For entry.
  trustProxyHops: 1,
});
server.requestTimeout = 0;
const port = Number(process.env.PORT || 38765);
server.listen(port, '127.0.0.1', () => console.log(`TANOCI MCP (local) on 127.0.0.1:${port} for ${origin}`));
for (const signal of ['SIGINT', 'SIGTERM']) process.on(signal, () => { server.close(); server.closeAllConnections(); process.exit(0); });
