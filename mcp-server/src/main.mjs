import { initializeApp } from 'firebase-admin/app';
import { getAuth } from 'firebase-admin/auth';
import { getFirestore } from 'firebase-admin/firestore';
import { DEFAULT_REDIRECT_HOSTS, createMcpServer } from './server.mjs';
import { FirestoreStore } from './store.mjs';
import { ApnsPusher } from './push.mjs';

// Cloud Run entry point. Pending tool calls and phone state live in Firestore (mcp_commands, mcp_presence), so a
// Claude call and the phone's long poll may reach different instances.
const origin = process.env.PUBLIC_ORIGIN;
if (!origin) { console.error('PUBLIC_ORIGIN is required (the public https origin of this service).'); process.exit(1); }

initializeApp();
const auth = getAuth();
const store = new FirestoreStore(getFirestore());
// #436: wakes a closed TANOCI app by push. The key comes from Secret Manager (--set-secrets APNS_KEY_P8=...);
// without it requests to a closed app fail as phone_offline, as before.
const { APNS_KEY_P8, APNS_KEY_ID, APNS_TEAM_ID, APNS_TOPIC = 'com.tanosi.glassapp' } = process.env;
const pusher = APNS_KEY_P8 && APNS_KEY_ID && APNS_TEAM_ID
  ? new ApnsPusher({ store, keyP8: APNS_KEY_P8, keyId: APNS_KEY_ID, teamId: APNS_TEAM_ID, topic: APNS_TOPIC }) : null;
console.log(pusher ? 'APNs push enabled' : 'APNs push disabled (APNS_KEY_P8, APNS_KEY_ID, APNS_TEAM_ID not set)');
const server = createMcpServer({
  store,
  pusher,
  origin,
  verifyIdToken: async token => (await auth.verifyIdToken(token, true)).uid,
  // Cloud Run's front end appends the caller's address as the last X-Forwarded-For entry. Raise this if a load balancer is added in front.
  trustProxyHops: Number(process.env.TRUST_PROXY_HOPS ?? 1),
  allowedRedirectHosts: (process.env.ALLOWED_REDIRECT_HOSTS ?? DEFAULT_REDIRECT_HOSTS.join(',')).split(',').map(s => s.trim()).filter(Boolean),
});
// Long polls and high-resolution photos can hold a request for up to 100 s.
server.requestTimeout = 0;
server.headersTimeout = 65_000;
server.keepAliveTimeout = 620_000;
const port = Number(process.env.PORT || 8080);
server.listen(port, '0.0.0.0', () => console.log(`TANOCI MCP listening on ${port}`));
for (const signal of ['SIGINT', 'SIGTERM']) process.on(signal, () => { server.close(); server.closeAllConnections(); pusher?.close(); });
