// Small key-value store used for devices, pairing codes, OAuth clients, codes and tokens, and the shared command relay.
// Every value is a plain object. Secrets are never stored, only their SHA-256 hashes as document ids.
//
// `transact(fn)` runs fn({ get, find, put, delete }) atomically: reads first, then writes (Firestore's rule).
// Every check-then-write that two requests could race on (pairing codes, OAuth codes, refresh, unlink, commands) goes through it.
//
// `watch(name, idOrFilters, onChange)` calls onChange(docs) with the current matching documents right away and after
// changes, until the returned function is called. On a listener error it calls onChange(null, error).
// Server instances use it to wake each other through the store.

const matches = (value, filters) => Object.entries(filters).every(([k, v]) => value[k] === v);

export class MemoryStore {
  constructor() { this.collections = new Map(); this.queue = Promise.resolve(); this.watchers = new Map(); }
  #col(name) {
    if (!this.collections.has(name)) this.collections.set(name, new Map());
    return this.collections.get(name);
  }
  /** Runs operations one at a time, so a transaction never interleaves with another store call. */
  #serial(fn) {
    const run = this.queue.then(fn);
    this.queue = run.then(() => {}, () => {});
    return run;
  }
  #find(name, filters) {
    return [...this.#col(name).entries()].filter(([, v]) => matches(v, filters)).map(([id, v]) => ({ id, ...structuredClone(v) }));
  }
  #ops(touched) {
    return {
      get: async (name, id) => { const v = this.#col(name).get(id); return v ? structuredClone(v) : null; },
      find: async (name, filters) => this.#find(name, filters),
      put: (name, id, value) => { this.#col(name).set(id, structuredClone(value)); touched?.add(name); },
      delete: (name, id) => { this.#col(name).delete(id); touched?.add(name); },
    };
  }
  /** Runs fn and then tells the watchers of every collection it changed. */
  async #mutate(fn) {
    const touched = new Set();
    try { return await fn(this.#ops(touched)); } finally { for (const name of touched) this.#notify(name); }
  }
  #notify(name) { for (const w of this.watchers.get(name) ?? []) setImmediate(() => this.#emit(w)); }
  #emit(w) {
    if (w.closed) return;
    if (typeof w.target === 'string') {
      const v = this.#col(w.name).get(w.target);
      w.onChange(v ? [{ id: w.target, ...structuredClone(v) }] : []);
    } else {
      w.onChange(this.#find(w.name, w.target));
    }
  }
  async transact(fn) { return this.#serial(() => this.#mutate(fn)); }
  async get(name, id) { return this.#serial(() => this.#ops().get(name, id)); }
  async put(name, id, value) { return this.#serial(() => this.#mutate(ops => ops.put(name, id, value))); }
  async delete(name, id) { return this.#serial(() => this.#mutate(ops => ops.delete(name, id))); }
  /** Reads and deletes in one step, so a one-time code can only be used once. */
  async take(name, id) { return this.transact(async tx => { const v = await tx.get(name, id); if (v) tx.delete(name, id); return v; }); }
  async findWhere(name, filters) { return this.#serial(() => this.#find(name, filters)); }
  async deleteWhere(name, filters) {
    return this.#serial(() => this.#mutate(ops => { for (const { id } of this.#find(name, filters)) ops.delete(name, id); }));
  }
  watch(name, target, onChange) {
    const w = { name, target, onChange, closed: false };
    if (!this.watchers.has(name)) this.watchers.set(name, new Set());
    this.watchers.get(name).add(w);
    setImmediate(() => this.#emit(w));
    return () => { w.closed = true; this.watchers.get(name)?.delete(w); };
  }
  /** Open watchers, for tests that check every listener is released. */
  get watcherCount() { return [...this.watchers.values()].reduce((n, set) => n + set.size, 0); }
}

export class FirestoreStore {
  constructor(db, prefix = 'mcp_') { this.db = db; this.prefix = prefix; }
  #col(name) { return this.db.collection(this.prefix + name); }
  #query(name, filters) {
    let q = this.#col(name);
    // Equality filters only: Firestore serves them by merging single-field indexes, no composite index needed.
    for (const [k, v] of Object.entries(filters)) q = q.where(k, '==', v);
    return q;
  }
  async transact(fn) {
    return this.db.runTransaction(async t => fn({
      get: async (name, id) => { const snap = await t.get(this.#col(name).doc(id)); return snap.exists ? snap.data() : null; },
      find: async (name, filters) => (await t.get(this.#query(name, filters).limit(200))).docs.map(d => ({ id: d.id, ...d.data() })),
      put: (name, id, value) => { t.set(this.#col(name).doc(id), value); },
      delete: (name, id) => { t.delete(this.#col(name).doc(id)); },
    }));
  }
  async get(name, id) { const snap = await this.#col(name).doc(id).get(); return snap.exists ? snap.data() : null; }
  async put(name, id, value) { await this.#col(name).doc(id).set(value); }
  async delete(name, id) { await this.#col(name).doc(id).delete(); }
  async take(name, id) { return this.transact(async tx => { const v = await tx.get(name, id); if (v) tx.delete(name, id); return v; }); }
  async findWhere(name, filters) {
    const snap = await this.#query(name, filters).limit(200).get();
    return snap.docs.map(d => ({ id: d.id, ...d.data() }));
  }
  async deleteWhere(name, filters) {
    for (;;) {
      const snap = await this.#query(name, filters).limit(200).get();
      if (snap.empty) return;
      const batch = this.db.batch();
      snap.docs.forEach(d => batch.delete(d.ref));
      await batch.commit();
    }
  }
  watch(name, target, onChange) {
    const onError = error => onChange(null, error);
    if (typeof target === 'string') {
      return this.#col(name).doc(target).onSnapshot(snap => onChange(snap.exists ? [{ id: snap.id, ...snap.data() }] : []), onError);
    }
    return this.#query(name, target).limit(200).onSnapshot(snap => onChange(snap.docs.map(d => ({ id: d.id, ...d.data() }))), onError);
  }
}
