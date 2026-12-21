import { createHash, sign } from 'node:crypto';
import { connect } from 'node:http2';
import { defineSecret } from 'firebase-functions/params';
import { HttpsError, onCall } from 'firebase-functions/v2/https';
import { getAuth } from 'firebase-admin/auth';
import { initializeApp } from 'firebase-admin/app';
import { FieldValue, getFirestore } from 'firebase-admin/firestore';
import { getStorage } from 'firebase-admin/storage';
import { GoogleAuth } from 'google-auth-library';
import Anthropic from '@anthropic-ai/sdk';

initializeApp();

const kakaoRestKey = defineSecret('KAKAO_REST_KEY');
// Shared with Android's brain relay in the same project (tanocibrain); never stored in the repository.
const anthropicApiKey = defineSecret('TANOCI_ANDROID_ANTHROPIC_KEY');
// Sign in with Apple key (Apple Developer → Keys) used to keep and revoke the app's Apple grant.
const appleKeyId = defineSecret('APPLE_SIGN_IN_KEY_ID');
const applePrivateKey = defineSecret('APPLE_SIGN_IN_PRIVATE_KEY');
const appleTeamId = 'P87KMS42KY';
// APNs auth key (Apple Developer → Keys, Apple Push Notifications service) for Live Activity push-to-start (#400).
const apnsKeyId = defineSecret('APNS_KEY_ID');
const apnsPrivateKey = defineSecret('APNS_PRIVATE_KEY');
const appleClientId = 'com.tanosi.glassapp';
const googleAuth = new GoogleAuth({ scopes: ['https://www.googleapis.com/auth/cloud-platform'] });
const chirpVoices: Record<string, string> = {
  'ko-KR': 'ko-KR-Chirp3-HD-Achernar',
  'en-US': 'en-US-Chirp3-HD-Achernar',
  'ja-JP': 'ja-JP-Chirp3-HD-Aoede',
  'cmn-CN': 'cmn-CN-Chirp3-HD-Achernar',
  'es-ES': 'es-ES-Chirp3-HD-Erinome',
  'de-DE': 'de-DE-Chirp3-HD-Leda',
  'fr-FR': 'fr-FR-Chirp3-HD-Laomedeia',
  'it-IT': 'it-IT-Chirp3-HD-Kore',
  'pt-BR': 'pt-BR-Chirp3-HD-Kore',
  'ru-RU': 'ru-RU-Chirp3-HD-Kore',
  'pl-PL': 'pl-PL-Chirp3-HD-Leda',
  'vi-VN': 'vi-VN-Chirp3-HD-Laomedeia',
  'th-TH': 'th-TH-Chirp3-HD-Achernar',
  'id-ID': 'id-ID-Chirp3-HD-Achernar',
  // #406: interpretation partner languages added after Android #113.
  'ar-XA': 'ar-XA-Chirp3-HD-Achernar',
  'tr-TR': 'tr-TR-Chirp3-HD-Achernar',
  'hi-IN': 'hi-IN-Chirp3-HD-Achernar',
  'nl-NL': 'nl-NL-Chirp3-HD-Achernar',
  'ur-IN': 'ur-IN-Chirp3-HD-Achernar',
  'nb-NO': 'nb-NO-Chirp3-HD-Achernar',
  'sv-SE': 'sv-SE-Chirp3-HD-Achernar',
  'da-DK': 'da-DK-Chirp3-HD-Achernar',
  'he-IL': 'he-IL-Chirp3-HD-Achernar',
  'fi-FI': 'fi-FI-Chirp3-HD-Achernar',
  'cs-CZ': 'cs-CZ-Chirp3-HD-Achernar',
  // No Chirp3-HD voice exists for these; female Wavenet/Standard voices instead.
  'ms-MY': 'ms-MY-Wavenet-A',
  'fil-PH': 'fil-PH-Wavenet-A',
  'is-IS': 'is-IS-Standard-B',
};
// Male voices for languages without Chirp3-HD. A language listed here never gets a `Chirp3-HD-Orus`
// name; one without a male voice (Icelandic) keeps its only voice.
const fallbackMaleVoices: Record<string, string> = {
  'ms-MY': 'ms-MY-Wavenet-B',
  'fil-PH': 'fil-PH-Wavenet-C',
  'is-IS': 'is-IS-Standard-B',
};
const region = 'asia-northeast3';
const rateWindowMillis = 60_000;
const requestLimitPerWindow = 90;
const allowedRouteModes = new Set(['BROAD_FIRST', 'SHORTEST', 'ACCESSIBLE']);
const nearbyCategories = ['CE7', 'CS2', 'FD6', 'BK9'];
// Every category group supported by Kakao Local's category search API.
const landmarkCategories = [
  'MT1', 'CS2', 'PS3', 'SC4', 'AC5', 'PK6', 'OL7', 'SW8', 'BK9',
  'CT1', 'AG2', 'PO3', 'AT4', 'AD5', 'FD6', 'CE7', 'HP8', 'PM9',
];
type JsonMap = Record<string, unknown>;

function requiredString(value: unknown, field: string, maxLength = 120): string {
  if (typeof value !== 'string' || value.trim().length === 0 || value.length > maxLength) {
    throw new HttpsError('invalid-argument', `${field} is invalid.`);
  }
  return value.trim();
}

function coordinate(value: unknown, field: string, min: number, max: number): number {
  const parsed = typeof value === 'number' ? value : Number(value);
  if (!Number.isFinite(parsed) || parsed < min || parsed > max) {
    throw new HttpsError('invalid-argument', `${field} is invalid.`);
  }
  return parsed;
}

function pointParams(data: JsonMap): { x: string; y: string } {
  return {
    x: String(coordinate(data.longitude, 'longitude', -180, 180)),
    y: String(coordinate(data.latitude, 'latitude', -90, 90)),
  };
}

function pcmFromWav(wav: Buffer): Buffer {
  if (wav.length < 44 || wav.toString('ascii', 0, 4) !== 'RIFF' || wav.toString('ascii', 8, 12) !== 'WAVE') {
    throw new Error('WAV header is invalid.');
  }
  let offset = 12;
  let validFormat = false;
  while (offset + 8 <= wav.length) {
    const name = wav.toString('ascii', offset, offset + 4);
    const size = wav.readUInt32LE(offset + 4);
    const start = offset + 8;
    const end = start + size;
    if (end > wav.length) throw new Error('WAV chunk is truncated.');
    if (name === 'fmt ') {
      validFormat = size >= 16 && wav.readUInt16LE(start) === 1 &&
        wav.readUInt16LE(start + 2) === 1 && wav.readUInt32LE(start + 4) === 24_000 &&
        wav.readUInt16LE(start + 14) === 16;
    }
    if (name === 'data') {
      if (!validFormat || size === 0 || size % 2 !== 0) throw new Error('WAV format is invalid.');
      return wav.subarray(start, end);
    }
    offset = end + (size % 2);
  }
  throw new Error('WAV data chunk is missing.');
}

async function enforceUserLimit(
  uid: string,
  collectionName = 'kakaoRateLimits',
  limit = requestLimitPerWindow,
): Promise<void> {
  const now = Date.now();
  const bucket = Math.floor(now / rateWindowMillis);
  const uidHash = createHash('sha256').update(uid).digest('hex');
  const firestore = getFirestore();
  const ref = firestore.collection(collectionName).doc(uidHash);
  await firestore.runTransaction(async (transaction) => {
    const snapshot = await transaction.get(ref);
    const count = snapshot.exists && snapshot.get('window') === bucket
      ? Number(snapshot.get('count') ?? 0)
      : 0;
    if (count >= limit) {
      throw new HttpsError('resource-exhausted', 'Too many map requests.');
    }
    transaction.set(ref, {
      uidHash,
      window: bucket,
      count: count + 1,
    });
  });
}

function buildRequests(operation: string, data: JsonMap): Array<{ path: string; params: URLSearchParams }> {
  const params = new URLSearchParams();
  switch (operation) {
    case 'searchPlaces':
      params.set('query', requiredString(data.query, 'query', 240));
      params.set('size', '15');
      return [{ path: '/v2/local/search/keyword.json', params }];
    case 'searchEvidence': {
      const path = requiredString(data.path, 'path', 50);
      const local = path === '/v2/local/search/keyword.json';
      if (!local && path !== '/v2/search/web' && path !== '/v2/search/blog') {
        throw new HttpsError('invalid-argument', 'path is invalid.');
      }
      const query = new URLSearchParams(requiredString(data.encodedQuery, 'encodedQuery', 4_000));
      const allowed = new Set(local ? ['query', 'size', 'x', 'y', 'radius', 'sort'] : ['query', 'size', 'sort']);
      const seen = new Set<string>();
      for (const [key] of query) {
        if (!allowed.has(key) || seen.has(key)) throw new HttpsError('invalid-argument', 'query is invalid.');
        seen.add(key);
      }
      requiredString(query.get('query'), 'query', 400);
      const size = coordinate(query.get('size'), 'size', 1, local ? 15 : 5);
      if (!Number.isInteger(size)) throw new HttpsError('invalid-argument', 'size is invalid.');
      if (local) {
        const x = query.get('x'), y = query.get('y');
        if ((x === null) !== (y === null)) throw new HttpsError('invalid-argument', 'point is invalid.');
        if (x !== null && y !== null) {
          coordinate(x, 'x', -180, 180); coordinate(y, 'y', -90, 90);
          coordinate(query.get('radius'), 'radius', 1, 20_000);
          if (query.get('sort') !== 'distance') throw new HttpsError('invalid-argument', 'sort is invalid.');
        }
      } else if (query.has('sort') && query.get('sort') !== 'recency') {
        throw new HttpsError('invalid-argument', 'sort is invalid.');
      }
      return [{ path, params: query }];
    }
    case 'searchCategory': {
      const point = pointParams(data);
      const category = requiredString(data.category, 'category', 3);
      if (!landmarkCategories.includes(category)) {
        throw new HttpsError('invalid-argument', 'category is invalid.');
      }
      const radius = coordinate(data.radius, 'radius', 1, 20_000);
      const size = coordinate(data.size, 'size', 1, 15);
      params.set('x', point.x);
      params.set('y', point.y);
      params.set('radius', String(Math.floor(radius)));
      params.set('size', String(Math.floor(size)));
      params.set('sort', 'distance');
      params.set('category_group_code', category);
      return [{ path: '/v2/local/search/category.json', params }];
    }
    case 'reverseGeocode': {
      const point = pointParams(data);
      params.set('x', point.x);
      params.set('y', point.y);
      return [{ path: '/v2/local/geo/coord2address.json', params }];
    }
    case 'searchNearbyPlaces': {
      const point = pointParams(data);
      params.set('x', point.x);
      params.set('y', point.y);
      params.set('radius', '500');
      params.set('size', '3');
      params.set('sort', 'distance');
      return nearbyCategories.map((category) => {
        const categoryParams = new URLSearchParams(params);
        categoryParams.set('category_group_code', category);
        return { path: '/v2/local/search/category.json', params: categoryParams };
      });
    }
    case 'findNearbyLandmark': {
      const point = pointParams(data);
      params.set('x', point.x);
      params.set('y', point.y);
      params.set('radius', '60');
      params.set('size', '1');
      params.set('sort', 'distance');
      return landmarkCategories.map((category) => {
        const categoryParams = new URLSearchParams(params);
        categoryParams.set('category_group_code', category);
        return { path: '/v2/local/search/category.json', params: categoryParams };
      });
    }
    case 'getWalkingRoute':
    case 'getPublicTransitRoute': {
      if (operation === 'getWalkingRoute') {
        const routeMode = requiredString(data.routeMode, 'routeMode', 20);
        if (!allowedRouteModes.has(routeMode)) {
          throw new HttpsError('invalid-argument', 'routeMode is invalid.');
        }
        params.set('route_mode', routeMode);
      }
      params.set('start_x', String(coordinate(data.startLongitude, 'startLongitude', -180, 180)));
      params.set('start_y', String(coordinate(data.startLatitude, 'startLatitude', -90, 90)));
      params.set('end_x', String(coordinate(data.endLongitude, 'endLongitude', -180, 180)));
      params.set('end_y', String(coordinate(data.endLatitude, 'endLatitude', -90, 90)));
      params.set('s_name', requiredString(data.startName, 'startName', 200));
      params.set('e_name', requiredString(data.endName, 'endName', 200));
      params.set('input_coord', 'WGS84');
      params.set('output_coord', 'WGS84');
      return [{ path: operation === 'getWalkingRoute' ? '/v2/routing/walk' : '/v2/routing/publictraffic', params }];
    }
    default:
      throw new HttpsError('invalid-argument', 'Unsupported map operation.');
  }
}

export const kakaoProxy = onCall(
  {
    region,
    enforceAppCheck: true,
    maxInstances: 20,
    secrets: [kakaoRestKey],
    timeoutSeconds: 20,
  },
  async (request) => {
    if (!request.auth) {
      throw new HttpsError('unauthenticated', 'Sign in is required.');
    }
    await enforceUserLimit(request.auth.uid);
    const body = request.data as JsonMap;
    const operation = requiredString(body.operation, 'operation', 40);
    const params = body.params;
    if (params === null || typeof params !== 'object' || Array.isArray(params)) {
      throw new HttpsError('invalid-argument', 'params must be an object.');
    }
    const requests = buildRequests(operation, params as JsonMap);
    const fetchKakao = async (upstreamRequest: { path: string; params: URLSearchParams }) => {
      const url = new URL(`https://dapi.kakao.com${upstreamRequest.path}`);
      url.search = upstreamRequest.params.toString();
      const response = await fetch(url, {
        headers: { Authorization: `KakaoAK ${kakaoRestKey.value()}` },
        signal: AbortSignal.timeout(15_000),
      });
      if (!response.ok) {
        throw new HttpsError('unavailable', `Map provider returned ${response.status}.`);
      }
      return await response.json() as { documents?: unknown[] };
    };
    if (operation === 'findNearbyLandmark') {
      const settled = await Promise.allSettled(requests.map(fetchKakao));
      const documents = settled.flatMap((result) =>
        result.status === 'fulfilled' ? result.value.documents ?? [] : []);
      if (documents.length > 0) return { documents };

      // A named building can exist at a junction without belonging to a
      // searchable place category. The name is only a fallback.
      const addressParams = new URLSearchParams(pointParams(params as JsonMap));
      const address = await fetchKakao({
        path: '/v2/local/geo/coord2address.json',
        params: addressParams,
      });
      const first = address.documents?.[0] as JsonMap | undefined;
      const road = first?.road_address as JsonMap | undefined;
      const buildingName = typeof road?.building_name === 'string'
        ? road.building_name.trim() : '';
      return { documents: [], buildingName };
    }
    const results = await Promise.all(requests.map(fetchKakao));
    if (operation === 'getWalkingRoute' || operation === 'getPublicTransitRoute' || operation === 'searchEvidence') {
      return results[0];
    }
    return {
      documents: results.flatMap((result) => result.documents ?? []),
    };
  },
);

export const googleWalking = onCall(
  { region, enforceAppCheck: true, maxInstances: 20, timeoutSeconds: 20 },
  async (request) => {
    if (!request.auth) throw new HttpsError('unauthenticated', 'Sign in is required.');
    await enforceUserLimit(request.auth.uid);
    const data = request.data as JsonMap;
    if (data === null || typeof data !== 'object' || Array.isArray(data)) {
      throw new HttpsError('invalid-argument', 'Request must be an object.');
    }
    const operation = requiredString(data.operation, 'operation', 10);
    const project = process.env.GCLOUD_PROJECT;
    if (!project) throw new HttpsError('unavailable', 'Google Cloud project is unavailable.');
    const client = await googleAuth.getClient();
    const headers = await client.getRequestHeaders('https://routes.googleapis.com/');
    const authorization = headers.get('authorization');
    if (!authorization) throw new HttpsError('unavailable', 'Google Maps authorization is unavailable.');
    let url: string;
    let body: JsonMap | undefined;
    let fieldMask: string;
    if (operation === 'search') {
      url = 'https://places.googleapis.com/v1/places:searchText';
      const latitude = data.originLatitude === undefined ? undefined : coordinate(data.originLatitude, 'originLatitude', -90, 90);
      const longitude = data.originLongitude === undefined ? undefined : coordinate(data.originLongitude, 'originLongitude', -180, 180);
      if ((latitude === undefined) !== (longitude === undefined)) {
        throw new HttpsError('invalid-argument', 'Both origin coordinates are required.');
      }
      const restrictionRadius = data.restrictionRadiusMeters === undefined
        ? undefined : coordinate(data.restrictionRadiusMeters, 'restrictionRadiusMeters', 500, 20_000);
      if (restrictionRadius !== undefined && (latitude === undefined || longitude === undefined)) {
        throw new HttpsError('invalid-argument', 'Restricted searches require origin coordinates.');
      }
      const latitudeDelta = restrictionRadius === undefined ? 0 : restrictionRadius / 111_320;
      const longitudeDelta = restrictionRadius === undefined ? 0 : restrictionRadius /
        (111_320 * Math.max(0.01, Math.cos((latitude ?? 0) * Math.PI / 180)));
      const query = requiredString(data.query, 'query', 120);
      if (restrictionRadius !== undefined && ['nearby', 'restaurants', 'food'].includes(query)) {
        url = 'https://places.googleapis.com/v1/places:searchNearby';
        body = {
          ...(['restaurants', 'food'].includes(query) ? { includedTypes: ['restaurant'] } : {}),
          maxResultCount: 20, rankPreference: 'DISTANCE', languageCode: 'ko',
          locationRestriction: { circle: { center: { latitude, longitude }, radius: restrictionRadius } },
        };
      } else {
        body = {
          textQuery: query, maxResultCount: 20, languageCode: 'ko',
          ...(latitude !== undefined && longitude !== undefined ? {
            ...(restrictionRadius === undefined ? {
              locationBias: { circle: { center: { latitude, longitude }, radius: 5_000 } },
            } : {
              locationRestriction: { rectangle: {
                low: { latitude: Math.max(-90, latitude - latitudeDelta), longitude: Math.max(-180, longitude - longitudeDelta) },
                high: { latitude: Math.min(90, latitude + latitudeDelta), longitude: Math.min(180, longitude + longitudeDelta) },
              } },
            }),
          } : {}),
        };
      }
      fieldMask = 'places.id,places.displayName,places.formattedAddress,places.location,places.primaryTypeDisplayName,places.rating,places.userRatingCount';
    } else if (operation === 'details' || operation === 'photos') {
      const placeID = requiredString(data.placeID, 'placeID', 200);
      if (!/^[A-Za-z0-9_-]+$/.test(placeID)) {
        throw new HttpsError('invalid-argument', 'Invalid place ID.');
      }
      url = `https://places.googleapis.com/v1/places/${placeID}?languageCode=ko`;
      fieldMask = operation === 'photos' ? 'photos' :
        'id,displayName,formattedAddress,location,primaryTypeDisplayName,rating,userRatingCount,nationalPhoneNumber,websiteUri,regularOpeningHours,reviews,priceLevel,accessibilityOptions,dineIn,delivery,takeout,servesLunch,servesDinner,servesVegetarianFood';
    } else if (operation === 'route') {
      const mode = requiredString(data.mode ?? 'WALK', 'mode', 10);
      if (!['WALK', 'TRANSIT'].includes(mode)) {
        throw new HttpsError('invalid-argument', 'Unsupported travel mode.');
      }
      url = 'https://routes.googleapis.com/directions/v2:computeRoutes';
      body = {
        origin: { location: { latLng: {
          latitude: coordinate(data.originLatitude, 'originLatitude', -90, 90),
          longitude: coordinate(data.originLongitude, 'originLongitude', -180, 180),
        } } },
        destination: { location: { latLng: {
          latitude: coordinate(data.destinationLatitude, 'destinationLatitude', -90, 90),
          longitude: coordinate(data.destinationLongitude, 'destinationLongitude', -180, 180),
        } } },
        travelMode: mode,
        ...(mode === 'TRANSIT' ? {
          computeAlternativeRoutes: true,
          transitPreferences: {
            allowedTravelModes: ['BUS', 'SUBWAY', 'TRAIN', 'LIGHT_RAIL', 'RAIL'],
            routingPreference: 'LESS_WALKING',
          },
        } : {}),
        languageCode: 'ko-KR',
        polylineQuality: 'HIGH_QUALITY',
      };
      fieldMask = 'routes.distanceMeters,routes.duration,routes.polyline.encodedPolyline,routes.legs.steps.polyline.encodedPolyline,routes.legs.steps.travelMode,routes.legs.steps.distanceMeters,routes.legs.steps.staticDuration,routes.legs.steps.navigationInstruction.instructions,routes.legs.steps.transitDetails';
    } else {
      throw new HttpsError('invalid-argument', 'Unsupported Google Maps operation.');
    }
    const isTransitRouteRequest = operation === 'route' && data.mode === 'TRANSIT';
    const requestBodies = isTransitRouteRequest && body
      ? [body, { ...body, computeAlternativeRoutes: false, transitPreferences: undefined }]
      : [body];
    let result: JsonMap = {};
    for (const [index, requestBody] of requestBodies.entries()) {
      const response = await fetch(url, {
        method: requestBody ? 'POST' : 'GET',
        headers: { Authorization: authorization, 'Content-Type': 'application/json',
          'X-Goog-User-Project': project, 'X-Goog-FieldMask': fieldMask },
        body: requestBody ? JSON.stringify(requestBody) : undefined,
        signal: AbortSignal.timeout(15_000),
      });
      if (!response.ok) {
        const provider = await response.json().catch(() => null) as
          { error?: { status?: string; message?: string } } | null;
        console.error('googleWalking provider failed', {
          operation, httpStatus: response.status,
          status: provider?.error?.status,
          message: provider?.error?.message?.slice(0, 500),
        });
        if (isTransitRouteRequest && index < requestBodies.length - 1) continue;
        throw new HttpsError('unavailable', `Google Maps returned ${response.status}.`);
      }
      result = await response.json() as JsonMap;
      if (!isTransitRouteRequest || (result.routes as unknown[] | undefined)?.length) break;
    }
    if (isTransitRouteRequest && !(result.routes as unknown[] | undefined)?.length) {
      console.warn('googleWalking returned no transit routes after retry');
    }
    if (operation === 'photos') {
      const photos = result.photos as Array<{ name?: string; authorAttributions?: Array<{ displayName?: string }> }> | undefined;
      const photoItems = await Promise.all((photos ?? []).slice(0, 10).map(async (photo) => {
        if (!photo.name || !/^places\/[A-Za-z0-9_-]+\/photos\/[A-Za-z0-9_-]+$/.test(photo.name)) return null;
        try {
          const media = await fetch(`https://places.googleapis.com/v1/${photo.name}/media?maxWidthPx=600&skipHttpRedirect=true`, {
            headers: { Authorization: authorization, 'X-Goog-User-Project': project },
            signal: AbortSignal.timeout(2_500),
          });
          if (!media.ok) return null;
          const { photoUri } = await media.json() as { photoUri?: string };
          return photoUri ? { uri: photoUri, credit: photo.authorAttributions?.map((author) => author.displayName).filter(Boolean).join(', ') ?? '' } : null;
        } catch { return null; }
      }));
      result.photoItems = photoItems.filter((item) => item !== null);
      delete result.photos;
    }
    return result;
  },
);

export const kakaoDriving = onCall(
  { region, enforceAppCheck: true, maxInstances: 20, secrets: [kakaoRestKey], timeoutSeconds: 20 },
  async (request) => {
    if (!request.auth) throw new HttpsError('unauthenticated', 'Sign in is required.');
    await enforceUserLimit(request.auth.uid);
    const data = request.data as JsonMap;
    if (data === null || typeof data !== 'object' || Array.isArray(data)) {
      throw new HttpsError('invalid-argument', 'Request must be an object.');
    }
    const startLat = coordinate(data.originLatitude, 'originLatitude', 33, 39);
    const startLon = coordinate(data.originLongitude, 'originLongitude', 124, 132);
    const endLat = coordinate(data.destinationLatitude, 'destinationLatitude', 33, 39);
    const endLon = coordinate(data.destinationLongitude, 'destinationLongitude', 124, 132);
    const url = new URL('https://apis-navi.kakaomobility.com/v1/directions');
    url.searchParams.set('origin', `${startLon},${startLat}`);
    url.searchParams.set('destination', `${endLon},${endLat}`);
    url.searchParams.set('summary', 'false');
    url.searchParams.set('priority', 'RECOMMEND');
    const response = await fetch(url, {
      headers: { Authorization: `KakaoAK ${kakaoRestKey.value()}` },
      signal: AbortSignal.timeout(15_000),
    });
    if (!response.ok) {
      console.error('kakaoDriving provider failed', { httpStatus: response.status });
      throw new HttpsError('unavailable', `Kakao Mobility returned ${response.status}.`);
    }
    const payload = await response.json() as { routes?: Array<{
      result_code?: number;
      summary?: { distance?: number; duration?: number };
      sections?: Array<{ roads?: Array<{ vertexes?: number[] }>;
        guides?: Array<{ x?: number; y?: number; guidance?: string }> }>;
    }> };
    const found = payload.routes?.find((item) => item.result_code === 0);
    if (!found || !Number.isFinite(found.summary?.distance) || !Number.isFinite(found.summary?.duration)) {
      return { route: null };
    }
    const points: Array<{ latitude: number; longitude: number }> = [];
    const guides: Array<{ latitude: number; longitude: number; text: string }> = [];
    for (const section of found.sections ?? []) {
      for (const guide of section.guides ?? []) {
        if (guides.length >= 100) break;
        if (Number.isFinite(guide.x) && Number.isFinite(guide.y) &&
            guide.x! >= 124 && guide.x! <= 132 && guide.y! >= 33 && guide.y! <= 39 &&
            typeof guide.guidance === 'string' && guide.guidance.length <= 300) {
          guides.push({ latitude: guide.y!, longitude: guide.x!, text: guide.guidance });
        }
      }
      for (const road of section.roads ?? []) {
        const vertices = road.vertexes ?? [];
        for (let index = 0; index + 1 < vertices.length && points.length < 5_000; index += 2) {
          const longitude = vertices[index];
          const latitude = vertices[index + 1];
          if (Number.isFinite(latitude) && Number.isFinite(longitude)
              && latitude >= 33 && latitude <= 39 && longitude >= 124 && longitude <= 132) {
            points.push({ latitude, longitude });
          }
        }
      }
    }
    return { route: {
      distanceMeters: Math.round(found.summary!.distance!),
      durationSeconds: Math.round(found.summary!.duration!),
      points,
      guides,
    } };
  },
);

export const chirpTts = onCall(
  { region, enforceAppCheck: true, maxInstances: 20, timeoutSeconds: 30 },
  async (request) => {
    const uid = request.auth?.uid;
    if (!uid) throw new HttpsError('unauthenticated', 'Sign in is required.');
    // Live interpretation speaks both lanes sentence by sentence: a busy minute needs 60+ calls.
    await enforceUserLimit(uid, 'chirpTtsRateLimits', 180);
    const data = request.data as JsonMap;
    const text = requiredString(data.text, 'text', 4_500);
    const languageCode = requiredString(data.languageCode ?? 'ko-KR', 'languageCode', 10);
    const voiceStyle = data.voiceStyle ?? 'female';
    if (voiceStyle !== 'female' && voiceStyle !== 'male') {
      throw new HttpsError('invalid-argument', 'voiceStyle is invalid.');
    }
    const voice = chirpVoices[languageCode] && voiceStyle === 'male'
      ? fallbackMaleVoices[languageCode] ?? `${languageCode}-Chirp3-HD-Orus` : chirpVoices[languageCode];
    if (!voice) throw new HttpsError('invalid-argument', 'languageCode is invalid.');
    if (Buffer.byteLength(text, 'utf8') > 4_500) {
      throw new HttpsError('invalid-argument', 'text is too long.');
    }

    try {
      const client = await googleAuth.getClient();
      const authorization = await client.getRequestHeaders('https://texttospeech.googleapis.com/');
      const token = authorization.get('authorization');
      if (!token) throw new Error('Google Cloud access token is unavailable.');
      const quotaProject = process.env.GCLOUD_PROJECT;
      if (!quotaProject) throw new Error('Google Cloud project ID is unavailable.');
      const response = await fetch('https://texttospeech.googleapis.com/v1/text:synthesize', {
        method: 'POST',
        headers: {
          Authorization: token,
          'Content-Type': 'application/json',
          'x-goog-user-project': quotaProject,
        },
        body: JSON.stringify({
          input: { text },
          voice: { languageCode, name: voice },
          audioConfig: { audioEncoding: 'LINEAR16', sampleRateHertz: 24_000 },
        }),
        signal: AbortSignal.timeout(20_000),
      });
      if (!response.ok) {
        const providerError = await response.json().catch(() => null) as {
          error?: { status?: unknown; message?: unknown };
        } | null;
        console.error('Google Cloud TTS request failed', {
          httpStatus: response.status,
          status: providerError?.error?.status,
          message: providerError?.error?.message,
        });
        throw new Error('Google Cloud TTS request failed.');
      }
      const body = await response.json() as { audioContent?: unknown };
      if (typeof body.audioContent !== 'string') throw new Error('Google Cloud TTS response is invalid.');
      const pcm = pcmFromWav(Buffer.from(body.audioContent, 'base64'));
      if (!pcm.length || pcm.length % 2 !== 0 || pcm.length > 8_000_000) {
        throw new Error('Google Cloud TTS audio is invalid.');
      }
      return { pcm: pcm.toString('base64') };
    } catch (error) {
      console.error('Chirp TTS synthesis failed', error instanceof Error ? error.message : 'Unknown error');
      throw new HttpsError('unavailable', 'Speech synthesis is unavailable.');
    }
  },
);

/**
 * The AI conversation brain (#377), the iOS twin of Android's `tanociBrain` relay (Play305).
 * Qwen Omni still hears the user; Claude reads the transcript, calls the app's own tools and
 * writes the reply. The key, model and effort stay here: the owner switches the model (or turns
 * the brain off, which sends the app back to Qwen) in Firestore `config/claudeBrain` without an
 * app update. Conversation text is never logged, only the failure kind.
 */
type BrainPolicy = { enabled: boolean; model: string; effort: 'low' | 'medium' | 'high' };
let brainPolicyCache: { value: BrainPolicy; readAt: number } | null = null;

async function brainPolicy(): Promise<BrainPolicy> {
  if (brainPolicyCache && Date.now() - brainPolicyCache.readAt < 60_000) return brainPolicyCache.value;
  const snapshot = await getFirestore().collection('config').doc('claudeBrain').get();
  const model = snapshot.get('model');
  const effort = snapshot.get('effort');
  const value: BrainPolicy = {
    enabled: snapshot.exists && snapshot.get('enabled') === true,
    model: typeof model === 'string' && /^claude-[a-z0-9-]{3,60}$/.test(model) ? model : 'claude-haiku-5-5',
    effort: effort === 'medium' || effort === 'high' ? effort : 'low',
  };
  brainPolicyCache = { value, readAt: Date.now() };
  return value;
}

let anthropicClient: Anthropic | null = null;

/** Only plain client tools from the app: name, description and a JSON object schema. */
function brainTools(value: unknown): Anthropic.Tool[] {
  if (!Array.isArray(value) || value.length > 40) throw new HttpsError('invalid-argument', 'tools is invalid.');
  return value.map((item) => {
    const tool = item as JsonMap;
    const name = requiredString(tool.name, 'tool.name', 64);
    if (!/^[a-zA-Z0-9_-]{1,64}$/.test(name)) throw new HttpsError('invalid-argument', 'tool.name is invalid.');
    const schema = tool.input_schema as JsonMap | undefined;
    if (!schema || typeof schema !== 'object' || Array.isArray(schema) || schema.type !== 'object') {
      throw new HttpsError('invalid-argument', 'tool.input_schema is invalid.');
    }
    const description = typeof tool.description === 'string' ? tool.description.slice(0, 4_000) : '';
    return { name, description, input_schema: schema as Anthropic.Tool.InputSchema };
  });
}

function brainMessages(value: unknown): Anthropic.MessageParam[] {
  if (!Array.isArray(value) || value.length === 0 || value.length > 120) {
    throw new HttpsError('invalid-argument', 'messages is invalid.');
  }
  return value.map((item) => {
    const message = item as JsonMap;
    if ((message.role !== 'user' && message.role !== 'assistant') ||
        !(typeof message.content === 'string' || Array.isArray(message.content))) {
      throw new HttpsError('invalid-argument', 'message is invalid.');
    }
    return { role: message.role, content: message.content } as Anthropic.MessageParam;
  });
}

export const claudeBrain = onCall(
  { region, enforceAppCheck: true, maxInstances: 30, timeoutSeconds: 40, secrets: [anthropicApiKey] },
  async (request) => {
    const uid = request.auth?.uid;
    if (!uid) throw new HttpsError('unauthenticated', 'Sign in is required.');
    const data = (request.data ?? {}) as JsonMap;
    const policy = await brainPolicy();
    // Asked once when a conversation starts: the app keeps Qwen when the brain is off.
    if (data.op === 'status') return { enabled: policy.enabled, model: policy.enabled ? policy.model : null };
    if (!policy.enabled) throw new HttpsError('failed-precondition', 'brain_disabled');
    await enforceUserLimit(uid, 'claudeBrainRateLimits', 60);
    if (Buffer.byteLength(JSON.stringify(data), 'utf8') > 600_000) {
      throw new HttpsError('invalid-argument', 'request is too large.');
    }
    const system = requiredString(data.system, 'system', 40_000);
    const tools = brainTools(data.tools ?? []);
    const messages = brainMessages(data.messages);

    anthropicClient ??= new Anthropic({ apiKey: anthropicApiKey.value().trim(), timeout: 15_000, maxRetries: 1 });
    try {
      const message = await anthropicClient.messages.create({
        model: policy.model,
        max_tokens: 2_048,
        // The app's instructions are the same for the whole conversation: cache them with the tools.
        system: [{ type: 'text', text: system, cache_control: { type: 'ephemeral' } }],
        tools,
        messages,
        thinking: { type: 'adaptive' },
        output_config: { effort: policy.effort },
      });
      return { stop_reason: message.stop_reason, content: message.content, model: message.model };
    } catch (error) {
      if (error instanceof Anthropic.BadRequestError) {
        // A history the API will not take (e.g. a thinking block bound elsewhere): the app clears and retries once.
        console.warn('claudeBrain rejected', { type: error.type, messages: messages.length });
        throw new HttpsError('invalid-argument', 'bad_request');
      }
      if (error instanceof Anthropic.RateLimitError) {
        console.warn('claudeBrain rate limited');
        throw new HttpsError('resource-exhausted', 'rate_limited');
      }
      if (error instanceof Anthropic.APIConnectionError) {
        console.error('claudeBrain connection failed');
      } else if (error instanceof Anthropic.APIError) {
        console.error('claudeBrain provider error', { status: error.status, type: error.type });
      } else {
        console.error('claudeBrain failed', error instanceof Error ? error.name : 'Unknown error');
      }
      throw new HttpsError('unavailable', 'brain_unavailable');
    }
  },
);

/** A short-lived client secret for Apple's token endpoints (an ES256 JWT signed with the key). */
function appleClientSecret(): string {
  const encode = (value: object) => Buffer.from(JSON.stringify(value)).toString('base64url');
  const now = Math.floor(Date.now() / 1000);
  const unsigned = `${encode({ alg: 'ES256', kid: appleKeyId.value().trim() })}.${encode({
    iss: appleTeamId, iat: now, exp: now + 300, aud: 'https://appleid.apple.com', sub: appleClientId,
  })}`;
  const key = applePrivateKey.value().replace(/\\n/g, '\n');
  const signature = sign('sha256', Buffer.from(unsigned), { key, dsaEncoding: 'ieee-p1363' });
  return `${unsigned}.${signature.toString('base64url')}`;
}

function appleRequest(endpoint: 'token' | 'revoke', fields: Record<string, string>): Promise<Response> {
  return fetch(`https://appleid.apple.com/auth/${endpoint}`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({ client_id: appleClientId, client_secret: appleClientSecret(), ...fields }),
    signal: AbortSignal.timeout(15_000),
  });
}

// Server-only (the Firestore rules match nothing here): the Apple refresh token of each account.
const appleSignInTokens = () => getFirestore().collection('appleSignInTokens');

/**
 * Called right after a Sign in with Apple. Exchanges the one-time authorization code for a
 * refresh token and keeps it, so withdrawing can revoke the Apple grant without asking again.
 */
export const storeAppleSignIn = onCall(
  { region, enforceAppCheck: true, maxInstances: 10, timeoutSeconds: 30, secrets: [appleKeyId, applePrivateKey] },
  async (request) => {
    const uid = request.auth?.uid;
    if (!uid) throw new HttpsError('unauthenticated', 'Sign in is required.');
    const code = (request.data as { code?: unknown } | null)?.code;
    if (typeof code !== 'string' || !code || code.length > 2048) {
      throw new HttpsError('invalid-argument', 'An authorization code is required.');
    }
    const appleUserId = (await getAuth().getUser(uid)).providerData
      .find((provider) => provider.providerId === 'apple.com')?.uid;
    if (!appleUserId) throw new HttpsError('failed-precondition', 'The account is not signed in with Apple.');
    if ((await getFirestore().collection('accountDeletionLocks').doc(uid).get()).exists) {
      throw new HttpsError('failed-precondition', 'The account is being deleted.');
    }

    const response = await appleRequest('token', { grant_type: 'authorization_code', code });
    const body = await response.json().catch(() => null) as {
      refresh_token?: unknown; id_token?: unknown; error?: unknown;
    } | null;
    if (!response.ok || typeof body?.refresh_token !== 'string' || typeof body.id_token !== 'string') {
      console.error('Apple token exchange failed', { httpStatus: response.status, error: body?.error });
      throw new HttpsError('unavailable', 'Could not finish the Apple sign-in.');
    }
    // The code must belong to the Apple account linked to this Firebase account.
    const claims = JSON.parse(Buffer.from(body.id_token.split('.')[1] ?? '', 'base64url').toString()) as {
      sub?: unknown;
    };
    if (claims.sub !== appleUserId) {
      throw new HttpsError('permission-denied', 'The Apple account does not match.');
    }
    // Store only while no withdrawal has started. Reading the lock in the same transaction
    // makes a withdrawal that starts during the Apple request win: the token is then never
    // written for a deleted account, and is revoked here instead.
    const firestore = getFirestore();
    const refreshToken = body.refresh_token;
    const stored = await firestore.runTransaction(async (transaction) => {
      const lock = await transaction.get(firestore.collection('accountDeletionLocks').doc(uid));
      if (lock.exists) return false;
      transaction.set(appleSignInTokens().doc(uid), {
        refreshToken, updatedAt: FieldValue.serverTimestamp(),
      });
      return true;
    });
    if (!stored) {
      try {
        const revoke = await appleRequest('revoke', { token: refreshToken, token_type_hint: 'refresh_token' });
        if (!revoke.ok) console.error('Apple revoke failed', { httpStatus: revoke.status });
      } catch (error) {
        console.error('Apple revoke failed', error instanceof Error ? error.message : 'Unknown error');
      }
      throw new HttpsError('failed-precondition', 'The account is being deleted.');
    }
    return { stored: true };
  },
);

export const deleteAccountData = onCall(
  { region, maxInstances: 10, timeoutSeconds: 540, secrets: [appleKeyId, applePrivateKey] },
  async (request) => {
    const uid = request.auth?.uid;
    if (!uid) throw new HttpsError('unauthenticated', 'Sign in is required.');

    const firestore = getFirestore();
    const userDocument = firestore.collection('users').doc(uid);
    const uidHash = createHash('sha256').update(uid).digest('hex');
    const lock = firestore.collection('accountDeletionLocks').doc(uid);

    // The lock is permanent: once set it is never lifted, not even after a failure. Lifting it
    // could let new writes in while an earlier call (one that outlived its timeout) is still
    // deleting. Every delete below is idempotent, so several calls may run at once safely; a
    // failed withdrawal leaves the account read-only until a retry finishes it.
    await lock.create({ createdAt: FieldValue.serverTimestamp() }).catch((error: { code?: number }) => {
      if (error.code !== 6) throw error; // 6 = ALREADY_EXISTS: an earlier call set it.
    });

    // From here the rules reject the account's reads and writes (Firestore and Storage), and
    // the deletes below remove whatever was accepted before. Wait for every delete to settle.
    const results = await Promise.allSettled([
      firestore.recursiveDelete(userDocument),
      getStorage().bucket().deleteFiles({ prefix: `users/${uid}/` }),
      ...['kakaoRateLimits', 'speechRateLimits', 'chirpTtsRateLimits', 'claudeBrainRateLimits'].map((collection) =>
        firestore.collection(collection).doc(uidHash).delete()),
    ]);
    if (results.some((result) => result.status === 'rejected')) {
      throw new HttpsError('internal', 'Could not delete all account data. Please try again.');
    }
    // Revoke the app's Apple grant with the token kept at sign-in (Apple requires this on
    // account deletion), the same way the app disconnects Google. Accounts that signed in
    // before tokens were kept have none. The data is already gone, so a failure is only logged.
    const appleToken = appleSignInTokens().doc(uid);
    const refreshToken = (await appleToken.get()).get('refreshToken') as unknown;
    let appleRevoked = false;
    if (typeof refreshToken === 'string') {
      try {
        const response = await appleRequest('revoke', { token: refreshToken, token_type_hint: 'refresh_token' });
        appleRevoked = response.ok;
        if (!response.ok) console.error('Apple revoke failed', { httpStatus: response.status });
      } catch (error) {
        console.error('Apple revoke failed', error instanceof Error ? error.message : 'Unknown error');
      }
    }
    await appleToken.delete().catch(() => {
      throw new HttpsError('internal', 'Could not delete all account data. Please try again.');
    });
    // Firebase never reuses a deleted uid, so the lock can stay.
    await getAuth().deleteUser(uid).catch((error: { code?: string }) => {
      if (error.code !== 'auth/user-not-found') {
        throw new HttpsError('internal', 'Could not delete all account data. Please try again.');
      }
    });
    return { deleted: true, appleRevoked };
  },
);

/** #400: the conversation statuses the app's Live Activity knows (VoiceConversationActivityAttributes.Status). */
const voiceActivityStatuses = new Set([
  'preparing', 'listening', 'thinking', 'searching', 'checkingMail', 'speaking', 'reconnecting', 'standby',
]);
let apnsToken: { value: string; issuedAt: number } | undefined;

/** APNs provider token (ES256 JWT). Apple accepts one for up to an hour and rejects refreshing it more than every 20 minutes. */
function apnsProviderToken(): string {
  const now = Math.floor(Date.now() / 1000);
  if (apnsToken && now - apnsToken.issuedAt < 40 * 60) return apnsToken.value;
  const encode = (value: object) => Buffer.from(JSON.stringify(value)).toString('base64url');
  const unsigned = `${encode({ alg: 'ES256', kid: apnsKeyId.value().trim() })}.${encode({ iss: appleTeamId, iat: now })}`;
  const key = apnsPrivateKey.value().replace(/\\n/g, '\n');
  const signature = sign('sha256', Buffer.from(unsigned), { key, dsaEncoding: 'ieee-p1363' });
  apnsToken = { value: `${unsigned}.${signature.toString('base64url')}`, issuedAt: now };
  return apnsToken.value;
}

/** Sends one push over HTTP/2 and resolves with APNs' status and reason. */
function sendApns(host: string, deviceToken: string, headers: Record<string, string>, body: string):
  Promise<{ status: number; reason?: string }> {
  return new Promise((resolve, reject) => {
    const session = connect(`https://${host}`);
    const finish = (error?: Error, result?: { status: number; reason?: string }) => {
      session.close();
      if (error) reject(error); else resolve(result!);
    };
    session.on('error', (error) => finish(error));
    session.setTimeout(10_000, () => finish(new Error('APNs timeout')));
    const request = session.request({ ':method': 'POST', ':path': `/3/device/${deviceToken}`, ...headers });
    let status = 0;
    let response = '';
    request.setEncoding('utf8');
    request.on('response', (responseHeaders) => { status = Number(responseHeaders[':status'] ?? 0); });
    request.on('data', (chunk: string) => { response += chunk; });
    request.on('end', () => {
      let reason: string | undefined;
      try { reason = response ? (JSON.parse(response) as { reason?: string }).reason : undefined; } catch { reason = undefined; }
      finish(undefined, { status, reason });
    });
    request.on('error', (error) => finish(error));
    request.end(body);
  });
}

/**
 * #400: iOS does not let a backgrounded app start a Live Activity, so a conversation started from the glasses button
 * appeared only ~20 s later. The app sends its push-to-start token here and APNs starts the activity at once.
 * The app then adopts that activity and keeps updating it locally.
 */
export const startVoiceActivity = onCall(
  { region, enforceAppCheck: true, maxInstances: 10, timeoutSeconds: 20, secrets: [apnsKeyId, apnsPrivateKey] },
  async (request) => {
    const uid = request.auth?.uid;
    if (!uid) throw new HttpsError('unauthenticated', 'Sign in is required.');
    await enforceUserLimit(uid, 'voiceActivityRateLimits', 20);
    const data = request.data as JsonMap;
    const token = requiredString(data.token, 'token', 400);
    if (!/^[0-9a-f]{64,400}$/i.test(token)) throw new HttpsError('invalid-argument', 'token is invalid.');
    const environment = data.environment === 'development' ? 'development' : 'production';
    const status = requiredString(data.status ?? 'preparing', 'status', 20);
    if (!voiceActivityStatuses.has(status)) throw new HttpsError('invalid-argument', 'status is invalid.');
    const title = requiredString(data.title ?? '음성 대화', 'title', 40);
    const contentState: JsonMap = { status, title, endingProgress: 0 };
    // ActivityKit decodes dates as seconds since 2001-01-01 (Swift's default Date coding).
    if (typeof data.startedAt === 'number' && Number.isFinite(data.startedAt)) contentState.startedAt = data.startedAt;
    const now = Math.floor(Date.now() / 1000);
    const payload = {
      aps: {
        timestamp: now,
        event: 'start',
        'content-state': contentState,
        'attributes-type': 'VoiceConversationActivityAttributes',
        attributes: {},
        alert: { title: 'TANOCI', body: 'AI 음성 대화를 시작했어요.' },
      },
    };
    const host = environment === 'development' ? 'api.sandbox.push.apple.com' : 'api.push.apple.com';
    try {
      const result = await sendApns(host, token, {
        authorization: `bearer ${apnsProviderToken()}`,
        'apns-push-type': 'liveactivity',
        'apns-topic': `${appleClientId}.push-type.liveactivity`,
        'apns-priority': '10',
        'apns-expiration': String(now + 60),
      }, JSON.stringify(payload));
      if (result.status !== 200) {
        console.error('APNs live activity start rejected', { status: result.status, reason: result.reason, environment });
        if (result.status === 403) apnsToken = undefined;
        return { started: false, reason: result.reason ?? `status ${result.status}` };
      }
      return { started: true };
    } catch (error) {
      console.error('APNs live activity start failed', { message: error instanceof Error ? error.message : String(error) });
      throw new HttpsError('unavailable', 'Push service is unavailable.');
    }
  },
);
