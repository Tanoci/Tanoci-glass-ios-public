import { randomUUID } from 'node:crypto';

// Relays Claude, ChatGPT and Gemini tool calls to each user's TANOCI phone app.
// Same model as Tanoci/tanoci-mcp server/bridge.mjs, but per signed-in user, and the relay state lives in the store
// (Firestore in production), so a Claude call and the phone's poll may reach different server instances.

export const MAX_PHOTO_BYTES = 1_200_000;
export const MAX_PHOTO_EDGE = 2048;
const MAX_TOOLS = 80;
const NAME = /^[a-z][a-z0-9_]{1,63}$/;
export const REQUEST_ARG = 'user_request';
export const RESERVED_TOOLS = new Set(['tanoci_status', 'tanoci_result']);
/** The AI apps that can connect. Records written before ChatGPT was added have no service: they are Claude's. */
export const SERVICES = ['claude', 'chatgpt', 'gemini'];
export const serviceOf = record => SERVICES.includes(record?.service) ? record.service : 'claude';

/**
 * Which services the phone takes requests from. A phone that sends `services` chose per service;
 * an older app sends only `allowed`, which then applies to every service.
 */
export function acceptsService(state, service) {
  if (!state?.allowed) return false;
  return typeof state.services === 'string' ? state.services.split(',').includes(service) : true;
}

/** Validates the tool catalog the phone app sends. The app is the single source of truth for its tools. */
export function sanitizeCatalog(value) {
  if (!Array.isArray(value) || value.length === 0 || value.length > MAX_TOOLS) throw new Error('invalid_catalog');
  const seen = new Set();
  return value.map(tool => {
    if (!tool || typeof tool !== 'object' || !NAME.test(tool.name ?? '') || seen.has(tool.name) || RESERVED_TOOLS.has(tool.name)) throw new Error('invalid_catalog');
    seen.add(tool.name);
    const description = String(tool.description ?? '');
    const title = String(tool.title ?? '');
    if (!description || description.length > 2000 || title.length > 80) throw new Error('invalid_catalog');
    const schema = tool.inputSchema;
    const props = schema?.properties;
    if (!schema || schema.type !== 'object' || !props || typeof props !== 'object' || Array.isArray(props) || JSON.stringify(schema).length > 8000
      || Object.hasOwn(schema.properties, REQUEST_ARG)) throw new Error('invalid_catalog');
    const timeoutSeconds = Number.isInteger(tool.timeoutSeconds) ? Math.min(100, Math.max(5, tool.timeoutSeconds)) : 35;
    const a = tool.annotations ?? {};
    // Only fields with a value: Firestore refuses documents that contain `undefined`.
    const annotations = Object.fromEntries(['readOnlyHint', 'destructiveHint', 'idempotentHint', 'openWorldHint']
      .filter(k => typeof a[k] === 'boolean').map(k => [k, a[k]]));
    return { name: tool.name, ...(title ? { title } : {}), description, timeoutSeconds, inputSchema: structuredClone(schema), annotations };
  });
}

/** The schema Claude sees: the app's schema plus the user's own words, which the phone shows when it asks to confirm. */
export function exposedSchema(schema) {
  const copy = structuredClone(schema);
  copy.properties[REQUEST_ARG] = { type: 'string', minLength: 1, maxLength: 500,
    description: "The user's request in their own words. The phone runs the tool right away (no second confirmation) and uses this to interpret it." };
  copy.required = [...new Set([...(Array.isArray(copy.required) ? copy.required : []), REQUEST_ARG])];
  return copy;
}

function imageResult(image) {
  if (image?.mimeType !== 'image/jpeg' || typeof image.data !== 'string'
    || image.data.length > Math.ceil(MAX_PHOTO_BYTES / 3) * 4 || !/^[A-Za-z0-9+/]+={0,2}$/.test(image.data)) throw new Error('invalid_image');
  const bytes = Buffer.from(image.data, 'base64');
  if (bytes.length < 4 || bytes.length > MAX_PHOTO_BYTES || bytes[0] !== 0xff || bytes[1] !== 0xd8
    || bytes.at(-2) !== 0xff || bytes.at(-1) !== 0xd9) throw new Error('invalid_image');
  if (![image.width, image.height].every(n => Number.isInteger(n) && n >= 1 && n <= MAX_PHOTO_EDGE)) throw new Error('invalid_dimensions');
  return { mimeType: 'image/jpeg', data: image.data, width: image.width, height: image.height };
}

const PENDING = new Set(['queued', 'dispatched']);
const MAX_PENDING = 5;
// Firestore documents hold at most 1 MiB, so a photo result is stored in parts of this size.
const IMAGE_PART_BYTES = 900_000;
// Records a server could not clean up (its instance stopped) are removed by a Firestore TTL policy on `expireAt`.
const KEEP_AFTER_DEADLINE_MS = 10 * 60 * 1000;

const withoutId = ({ id, ...rest }) => rest;
const imageKeys = (id, image) => image ? Array.from({ length: image.parts }, (_, n) => `${id}_${image.submission}_${n}`) : [];
const byAge = (a, b) => a.createdAt - b.createdAt || (a.id < b.id ? -1 : 1);

/**
 * Store layout (collection names get the store's `mcp_` prefix):
 * - presence/{uid}: the phone's last reported state { sessionId, allowed, services, glassesConnected, appActive, seenAt }.
 *   `allowed` is true while any service is on; `services` lists the ones that are ("claude,chatgpt,gemini"), absent for older apps.
 * - commands/{id}: { uid, sessionId, service, tool, argsJson, request, state: queued|dispatched|done|failed, createdAt, expiresAt,
 *   value (when done), reason (when failed) }
 * - commandImages/{id}_{submission}_{n}: parts of a photo result. Each submission has its own key, so a refused
 *   duplicate never deletes the parts of the accepted one.
 * - photoLimits/{uid}: { at } for the photo cooldown
 * - activeDevices/{uid}: written by the server on registration; polls check it inside their transaction, so a replaced
 *   phone can neither write presence nor take a command.
 * Only the server instance that took the AI app's call waits for its result; the others wake it by writing the command.
 */
export class DeviceHub {
  constructor({ store, now = Date.now, staleMs = 15_000, longPollMs = 6_000, photoCooldownMs = 5_000,
    asleepMs = 75_000, wakeWaitMs = 65_000, pusher = null, wakeCallMs = 40_000, wakeKeepMs = 10 * 60 * 1000,
    alertAfterMs = 4_000, followUpMs = 45_000 } = {}) {
    if (!store) throw new Error('DeviceHub needs a store');
    // A phone seen within `asleepMs` is only asleep: iOS can pause TANOCI in the background for up to about a minute.
    // Its commands wait `wakeWaitMs` more for the next poll instead of failing right away as offline.
    // #436: a phone that can be reached by push (`pusher` and a stored push token) is woken instead: its request is
    // kept for `wakeKeepMs`, the AI app's call waits `wakeCallMs`, and if the phone has not run it by then the AI app is
    // told to ask the user to tap the TANOCI notification and to fetch the result with `tanoci_result` (`followUp`).
    Object.assign(this, { store, now, staleMs, longPollMs, photoCooldownMs, asleepMs, wakeWaitMs, pusher, wakeCallMs, wakeKeepMs,
      alertAfterMs, followUpMs });
    this.waitingPolls = new Map(); // uid -> ends the poll this instance holds for that phone
    this.open = new Set(); // ends every wait this instance holds (server shutdown)
    this.timers = new Set(); // notification pushes still to send (#436)
  }

  async status(uid, service = 'claude') {
    const p = await this.store.get('presence', uid);
    const online = !!p && this.now() - p.seenAt < this.staleMs;
    const busy = online && (await this.store.findWhere('commands', { uid })).some(c => PENDING.has(c.state));
    // Paused in the background for a moment: requests wait for it to wake (see `run`).
    const asleep = !online && !!p && this.now() - p.seenAt < this.asleepMs;
    // Whether the phone takes this service's requests, apart from being online: a paused phone with it turned off
    // must be told so, not "it runs when TANOCI wakes".
    const serviceAllowed = !!p && acceptsService(p, service);
    const pushReady = !online && await this.#canPush(uid);
    return { phoneOnline: online, phoneAsleep: asleep, serviceAllowed, acceptingRequests: online && serviceAllowed, appActive: online && p.appActive,
      glassesConnected: online && p.glassesConnected, busy, pushReady };
  }

  /** The phone sent a push token and the server can send pushes. */
  async #canPush(uid) {
    return !!this.pusher && !!(await this.store.get('pushTokens', uid));
  }

  /** `deviceId` is the hash of the polling phone's device token (its `activeDevices` entry). */
  async poll(uid, deviceId, body, signal) {
    if (!body || typeof body.sessionId !== 'string' || !/^[a-zA-Z0-9-]{20,60}$/.test(body.sessionId)
      || typeof body.allowed !== 'boolean' || typeof body.glassesConnected !== 'boolean'
      || (body.services !== undefined && (!Array.isArray(body.services) || body.services.length > SERVICES.length
        || !body.services.every(x => SERVICES.includes(x))))) throw new Error('invalid_device_state');
    this.waitingPolls.get(uid)?.();
    const first = await this.#take(uid, deviceId, body, { touch: true });
    if (first.replaced) throw new Error('device_replaced');
    const { command } = first;
    if (body.waitForCommand !== true || !body.allowed || signal?.aborted) return { command };
    if (command) return { command, longPoll: true };
    return new Promise(resolve => {
      let settled = false, checking = false, again = false;
      const finish = (cmd = null) => {
        if (settled) return;
        settled = true;
        clearTimeout(timer);
        unwatch();
        signal?.removeEventListener('abort', cancel);
        if (this.waitingPolls.get(uid) === finish) this.waitingPolls.delete(uid);
        this.open.delete(cancel);
        resolve({ command: cmd, longPoll: true });
      };
      const cancel = () => finish();
      // A new queued command may have been added on any instance: try to take it (one check at a time).
      const check = async () => {
        if (settled) return;
        if (checking) { again = true; return; }
        checking = true;
        try {
          do {
            again = false;
            const next = await this.#take(uid, deviceId, body);
            if (next.replaced || next.superseded) return finish();
            if (next.command) return finish(next.command);
          } while (again && !settled);
        } catch { finish(); } finally { checking = false; }
      };
      const timer = setTimeout(cancel, this.longPollMs);
      const unwatch = this.store.watch('commands', { uid, state: 'queued' }, (docs, error) => {
        if (error) cancel(); else if (docs.length) void check();
      });
      this.waitingPolls.set(uid, finish);
      this.open.add(cancel);
      signal?.addEventListener('abort', cancel, { once: true });
    });
  }

  /**
   * The phone runs one command at a time; the next one is handed out after its result arrives.
   * The phone polls only after it finished (and reported) a command, so a poll while one is still out means the phone
   * never got it or its result was lost: hand out the same id again. The phone skips ids it already ran and resends their result.
   * Commands past their deadline, or from another phone session, end here, so they are never handed out again.
   * With `touch`, the phone's state is recorded in the same step. An unchanged state is rewritten only every staleMs / 2.
   * Without `touch` (a waiting poll that woke up), a poll whose session the phone has since replaced ends without
   * touching any command: it may be an old long poll still held by another instance.
   * Everything happens only while this phone is still the account's active device.
   */
  async #take(uid, deviceId, body, { touch = false } = {}) {
    const state = { sessionId: body.sessionId, allowed: body.allowed, glassesConnected: body.glassesConnected, appActive: body.appActive === true };
    // Stored as one sorted string, so an unchanged choice compares equal and the presence is not rewritten each poll.
    if (Array.isArray(body.services)) state.services = SERVICES.filter(x => body.services.includes(x)).join(',');
    const picked = await this.store.transact(async tx => {
      const now = this.now();
      const active = await tx.get('activeDevices', uid);
      if (active?.tokenId !== deviceId) return { replaced: true };
      const presence = await tx.get('presence', uid);
      // A waiting poll whose session or service choice the phone has since replaced ends without touching commands:
      // its old choice must not fail a command the newer choice allows.
      if (!touch && (presence?.sessionId !== body.sessionId || presence?.services !== state.services)) return { superseded: true };
      const commands = await tx.find('commands', { uid });
      if (touch && (!presence || now - presence.seenAt >= this.staleMs / 2
        || Object.entries(state).some(([k, v]) => presence[k] !== v))) tx.put('presence', uid, { ...state, seenAt: now });
      const live = [];
      for (const c of commands.filter(c => PENDING.has(c.state)).sort(byAge)) {
        // A wake command (#436) has no session yet: the app was closed, and the session it starts takes it.
        const otherSession = c.sessionId != null && c.sessionId !== body.sessionId;
        const reason = now >= c.expiresAt ? 'timeout' : (otherSession || !body.allowed) ? 'device_session_ended'
          : !acceptsService(state, serviceOf(c)) ? 'requests_disabled' : null;
        if (reason) tx.put('commands', c.id, { ...withoutId(c), state: 'failed', reason });
        else live.push(c);
      }
      const next = live.find(c => c.state === 'dispatched') ?? live[0];
      if (next?.state === 'queued') tx.put('commands', next.id, { ...withoutId(next), state: 'dispatched', sessionId: body.sessionId });
      return { command: next ?? null };
    });
    if (!('command' in picked)) return picked;
    const c = picked.command;
    return { command: c && { id: c.id, service: serviceOf(c), tool: c.tool, args: JSON.parse(c.argsJson), request: c.request, expiresAt: c.expiresAt } };
  }

  /**
   * `signal`: the AI app's call. When it ends first (the app gave up or the connection closed), a command the phone has
   * not taken yet is cancelled, so a request the user was told failed never runs later when the phone wakes.
   */
  async run(uid, tool, args, request, timeoutSeconds, service = 'claude', signal) {
    if (signal?.aborted) throw new Error('cancelled');
    const id = randomUUID();
    const now = this.now();
    // Plain reads, no transaction: a transaction that reads the user's commands would make parallel calls wait on
    // each other. The queue limit is a guard, so two calls racing past it by one is acceptable.
    const [p, commands] = await Promise.all([this.store.get('presence', uid), this.store.findWhere('commands', { uid })]);
    const pending = commands.filter(c => PENDING.has(c.state) && now < c.expiresAt);
    // #442: the same request is already waiting for the user to tap the notification. An AI app that does not know
    // tanoci_result yet (ChatGPT keeps its tool list until the user refreshes the connector) calls the tool again
    // instead: hand it that request's result rather than running it twice.
    const argsJson = JSON.stringify(args);
    const same = commands.find(c => c.wake && (PENDING.has(c.state) || c.state === 'done') && now < c.expiresAt
      && serviceOf(c) === service && c.tool === tool && c.argsJson === argsJson && c.request === request);
    if (same) {
      console.log(JSON.stringify({ event: 'wake_reused', service, tool }));
      return this.#settle(uid, same.id, this.wakeCallMs, signal);
    }
    // Not polling right now (closed, or paused by iOS): wake it by push when it can be reached (#436).
    const wake = (!p || now - p.seenAt >= this.staleMs) && await this.#canPush(uid);
    if (!wake && (!p || now - p.seenAt >= this.asleepMs)) throw new Error('phone_offline');
    // TANOCI not on the screen may be paused before its next poll (iOS wakes it about once a minute), however recently
    // it polled: give such a command the wait for that poll. A phone with TANOCI on screen polls right away.
    const mayBePaused = !!p && (now - p.seenAt >= this.staleMs || !p.appActive);
    // A closed app's last state can be old; the phone checks its switch again when it takes the request.
    if (p && !acceptsService(p, service)) throw new Error('requests_disabled');
    if (pending.length >= MAX_PENDING) throw new Error('busy');
    if (tool === 'capture_glasses_photo') {
      // One small document per user, so this transaction never waits on the command queue.
      const allowed = await this.store.transact(async tx => {
        const last = await tx.get('photoLimits', uid);
        if (last && now - last.at < this.photoCooldownMs) return false;
        tx.put('photoLimits', uid, { at: now });
        return true;
      });
      if (!allowed) throw new Error('photo_cooldown');
    }
    if (wake) return this.#runWaking(uid, id, now, { service, tool, args, request, timeoutSeconds }, pending.length, signal);
    // Waiting behind earlier commands counts toward the deadline, so a queued call cannot hang forever.
    const expiresAt = now + timeoutSeconds * 1000 + pending.length * 15_000 + (mayBePaused ? this.wakeWaitMs : 0);
    // Cancelled while the checks above waited on the store: never queue it.
    if (signal?.aborted) throw new Error('cancelled');
    await this.store.put('commands', id, { uid, sessionId: p.sessionId, service, tool, argsJson: JSON.stringify(args), request, state: 'queued',
      createdAt: now, expiresAt, expireAt: new Date(expiresAt + KEEP_AFTER_DEADLINE_MS) });
    if (signal) {
      const cancel = () => void this.#cancelQueued(id).catch(() => {});
      signal.addEventListener('abort', cancel, { once: true });
      // Cancelled while the command was being stored, before the listener existed: cancel it now.
      if (signal.aborted) cancel();
      return this.#outcome(id, expiresAt).finally(() => signal.removeEventListener('abort', cancel));
    }
    return this.#outcome(id, expiresAt);
  }

  /**
   * #436: the phone is closed or paused. The command is kept (any session of the phone may take it) and the phone is
   * woken: a silent push at once, and a notification to tap if it has not taken the command shortly after. The AI
   * app's call waits `wakeCallMs`; if the phone has not finished by then, it answers `waiting_for_app` with the
   * request id instead of failing, so the conversation goes on and the result is fetched later with `followUp`.
   * The call ending early (the AI app gave up) does not cancel the command: the user may still tap the notification.
   */
  async #runWaking(uid, id, now, { service, tool, args, request, timeoutSeconds }, queued, signal) {
    if (signal?.aborted) throw new Error('cancelled');
    const expiresAt = now + this.wakeKeepMs + timeoutSeconds * 1000 + queued * 15_000;
    await this.store.put('commands', id, { uid, sessionId: null, wake: true, service, tool, argsJson: JSON.stringify(args), request,
      state: 'queued', createdAt: now, expiresAt, expireAt: new Date(expiresAt + KEEP_AFTER_DEADLINE_MS) });
    void this.pusher.send(uid, 'background', { service });
    const alert = setTimeout(async () => {
      this.timers.delete(alert);
      try {
        const c = await this.store.get('commands', id);
        if (c?.state === 'queued') await this.pusher.send(uid, 'alert', { service });
      } catch {}
    }, this.alertAfterMs);
    this.timers.add(alert);
    alert.unref?.();
    return this.#settle(uid, id, this.wakeCallMs, signal);
  }

  /**
   * The result of a request that was waiting for the phone (`waiting_for_app`). Waits up to `followUpMs` more.
   * Another user's id, or one already fetched, is unknown.
   */
  async followUp(uid, id, signal) {
    if (typeof id !== 'string' || !/^[0-9a-f-]{36}$/.test(id)) throw new Error('unknown_request');
    const c = await this.store.get('commands', id);
    if (!c || c.uid !== uid || !c.wake) throw new Error('unknown_request');
    return this.#settle(uid, id, this.followUpMs, signal);
  }

  /** Waits up to `waitMs` for a wake command; its result is handed out once, then the command is removed. */
  async #settle(uid, id, waitMs, signal) {
    const c = await this.#waitFor(id, this.now() + waitMs, signal);
    if (c?.state === 'done') {
      try { return await this.#value(id, c.value); } finally { void this.#discard(id, c.value?.image).catch(() => {}); }
    }
    if (c?.state === 'failed' || !c) {
      void this.#discard(id).catch(() => {});
      throw new Error(c?.reason ?? 'timeout');
    }
    // Past its deadline and still not run: it is over.
    if (this.now() >= c.expiresAt) {
      await this.#cancelQueued(id, 'timeout').catch(() => {});
      void this.#discard(id).catch(() => {});
      throw new Error('timeout');
    }
    return { ok: false, waiting: true, status: 'waiting_for_app', requestId: id, taken: c.state === 'dispatched' };
  }

  /** The command once it is done or failed, or as it is when `until` passes or the call ends. Never changes it. */
  #waitFor(id, until, signal) {
    return new Promise(resolve => {
      let settled = false, last = null;
      const finish = c => {
        if (settled) return;
        settled = true;
        clearTimeout(timer);
        unwatch();
        this.open.delete(stop);
        signal?.removeEventListener('abort', stop);
        resolve(c);
      };
      const stop = () => finish(last);
      const timer = setTimeout(async () => {
        try { finish(await this.store.get('commands', id)); } catch { finish(last); }
      }, Math.max(0, until - this.now()));
      const unwatch = this.store.watch('commands', id, docs => {
        if (!docs) return;
        last = docs[0] ?? null;
        if (!last || last.state === 'done' || last.state === 'failed') finish(last);
      });
      this.open.add(stop);
      signal?.addEventListener('abort', stop, { once: true });
    });
  }

  /** Ends a command that no phone has taken yet. One already handed out runs and reports as usual. */
  async #cancelQueued(id, reason = 'cancelled') {
    await this.store.transact(async tx => {
      const c = await tx.get('commands', id);
      if (c?.state === 'queued') tx.put('commands', id, { ...c, state: 'failed', reason });
    });
  }

  /** Waits until the command is done or failed (written by any instance), or its deadline passes. */
  #outcome(id, expiresAt) {
    return new Promise((resolve, reject) => {
      let settled = false;
      const end = () => {
        if (settled) return false;
        settled = true;
        clearTimeout(timer);
        unwatch();
        this.open.delete(abandon);
        return true;
      };
      const conclude = async c => {
        if (!end()) return;
        try {
          if (c?.state === 'done') resolve(await this.#value(id, c.value));
          else reject(new Error(c?.reason ?? 'bridge_stopped'));
        } catch (e) {
          reject(e);
        } finally {
          void this.#discard(id, c?.value?.image).catch(() => {});
        }
      };
      // Shutdown: give up waiting but keep the command, so the phone's result is still accepted (and later expires).
      const abandon = () => { if (end()) reject(new Error('bridge_stopped')); };
      const timer = setTimeout(async () => {
        if (settled) return;
        // A result may have landed at the last moment: keep it. Otherwise the call is over for every instance.
        let c;
        try {
          c = await this.store.transact(async tx => {
            const current = await tx.get('commands', id);
            if (!current || !PENDING.has(current.state)) return current;
            const failed = { ...current, state: 'failed', reason: 'timeout' };
            tx.put('commands', id, failed);
            return failed;
          });
        } catch { c = null; }
        void conclude(c ?? { state: 'failed', reason: 'timeout' });
      }, Math.max(0, expiresAt - this.now()));
      const unwatch = this.store.watch('commands', id, docs => {
        if (!docs) return; // listener error: the deadline still ends the call
        const c = docs[0];
        if (!c) void conclude(null);
        else if (c.state === 'done' || c.state === 'failed') void conclude(c);
      });
      this.open.add(abandon);
    });
  }

  async #value(id, v) {
    const value = { ok: v.ok, status: v.status, message: v.message ?? '' };
    if (typeof v.resultJson === 'string') value.result = JSON.parse(v.resultJson);
    if (v.image) {
      const parts = [];
      for (const key of imageKeys(id, v.image)) {
        const part = await this.store.get('commandImages', key);
        if (!part) throw new Error('invalid_image');
        parts.push(Buffer.from(part.data));
      }
      value.image = { mimeType: v.image.mimeType, data: Buffer.concat(parts).toString('base64'), width: v.image.width, height: v.image.height };
    }
    return value;
  }

  async #discard(id, image) {
    for (const key of imageKeys(id, image)) await this.store.delete('commandImages', key);
    await this.store.delete('commands', id);
  }

  async result(uid, body) {
    const id = body?.id;
    if (typeof id !== 'string' || !/^[0-9a-f-]{36}$/.test(id)) throw new Error('stale_result');
    let value, image;
    if (typeof body.error === 'string') {
      value = { ok: false, status: /^[a-z_]{1,64}$/.test(body.error) ? body.error : 'failed', message: '' };
    } else {
      const message = typeof body.message === 'string' ? body.message.slice(0, 4000) : '';
      const status = typeof body.status === 'string' && /^[a-z_]{1,64}$/.test(body.status) ? body.status : 'completed';
      value = { ok: body.ok !== false, status, message };
      if (body.result !== undefined) {
        const json = JSON.stringify(body.result);
        if (json.length > 60_000) throw new Error('result_too_large');
        value.resultJson = json;
      }
      if (body.image) image = imageResult(body.image);
    }
    const isOpen = c => c && c.uid === uid && c.state === 'dispatched' && c.sessionId === body.sessionId;
    if (image) {
      // The parts go in before the result, so whoever wakes on the result finds the whole photo.
      if (!isOpen(await this.store.get('commands', id))) throw new Error('stale_result');
      const bytes = Buffer.from(image.data, 'base64');
      const expireAt = new Date(this.now() + KEEP_AFTER_DEADLINE_MS);
      value.image = { mimeType: image.mimeType, width: image.width, height: image.height,
        submission: randomUUID(), parts: Math.ceil(bytes.length / IMAGE_PART_BYTES) };
      const keys = imageKeys(id, value.image);
      for (let n = 0; n < keys.length; n++) {
        await this.store.put('commandImages', keys[n], { uid, data: bytes.subarray(n * IMAGE_PART_BYTES, (n + 1) * IMAGE_PART_BYTES), expireAt });
      }
    }
    const now = this.now();
    const refused = await this.store.transact(async tx => {
      const c = await tx.get('commands', id);
      if (!isOpen(c)) return 'stale_result';
      if (now >= c.expiresAt) { tx.put('commands', id, { ...c, state: 'failed', reason: 'timeout' }); return 'expired_result'; }
      tx.put('commands', id, { ...c, state: 'done', value });
      return null;
    });
    if (refused) {
      // Only this submission's own parts: another submission of the same result may have been accepted.
      for (const key of imageKeys(id, value.image)) await this.store.delete('commandImages', key);
      throw new Error(refused);
    }
  }

  /**
   * The phone registered again (as device `deviceId`): the old session's commands end, and the phone counts as offline
   * until its next poll. Skipped when an even newer registration already replaced this one, so a slow cleanup never
   * wipes the newer phone's state.
   */
  async stop(uid, deviceId) {
    const done = await this.store.transact(async tx => {
      const active = await tx.get('activeDevices', uid);
      if (active?.tokenId !== deviceId) return false;
      for (const c of await tx.find('commands', { uid })) {
        if (PENDING.has(c.state)) tx.put('commands', c.id, { ...withoutId(c), state: 'failed', reason: 'bridge_stopped' });
      }
      tx.delete('presence', uid);
      return true;
    });
    if (done) this.waitingPolls.get(uid)?.();
  }

  /** This instance is shutting down: end its long polls and waits. Commands stay in the store for the other instances. */
  close() {
    for (const end of [...this.open]) end();
    for (const timer of this.timers) clearTimeout(timer);
    this.timers.clear();
  }
}
