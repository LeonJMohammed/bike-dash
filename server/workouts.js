// Workouts for Bike Dash's Workouts screen, served by the same PC service as the Spotify token
// swap and the Strava routes (spotify-token-service.js), at jlmoh.com/bike-dash/workouts/...
//
//   GET /bike-dash/workouts?source=hub        Authorization: Bearer <app key>
//       -> { source, stale, workouts: [{ id, source, name, sport, totalSeconds, totalIsEstimate,
//                                        stepCount, updatedAt }] }
//   GET /bike-dash/workouts/<source>/<id>     Authorization: Bearer <app key>   -> one workout,
//       in the common format below
//   GET /bike-dash/workouts/health            -> { ok, configured, hub: {...}, hrZones }   (monitors)
//
// The app key is the routes app key (strava-routes.js): same auth, same hosting.
//
// Sources:
//   hub     Training Hub's Workout builder: data/workouts.json in the race-tracker folder, read
//           straight from the file (Training Hub writes it atomically). Only bike legs: a brick
//           gives its bike leg, named "<workout> (bike)"; run and swim workouts are left out.
//   garmin  Garmin Connect's workout library (not yet: phase 3 of the workouts brief).
//
// Common format (the app never needs to know where a workout came from):
//   { id, source, name, sport: "cycling", updatedAt, totalSeconds, totalIsEstimate, stepCount,
//     hrZones: { from, zones: [{ zone, low, high }] },
//     steps: [ step | { type: "repeat", count, steps: [step...] } ] }
//   step = { type: warmup|interval|recovery|rest|cooldown|other, name,
//            duration: { kind: "time", seconds } | { kind: "distance", meters } | { kind: "lapButton" }
//                    | { kind: "hrBelow", bpm } | { kind: "hrAbove", bpm },
//            target: { kind: "none" } | { kind: "hrZone", zone, low, high } | { kind: "hrRange", low, high }
//                  | { kind: "cadence", low, high } | { kind: "speed", low, high }  (km/h)
//                  | { kind: "power", low, high },
//            secondaryTarget?: (a target), notes? }
//
// HR zones are turned into bpm here, from the Garmin heart rate zones Training Hub keeps
// (data/garmin/raw/performance.json.gz, refreshed by its daily Garmin sync).
'use strict';

const fs = require('fs');
const path = require('path');
const zlib = require('zlib');
const { isRoutesConfigured, isAppKey } = require('./strava-routes');

const WORKOUTS_BASE = '/bike-dash/workouts';
const SOURCES = ['hub', 'garmin'];
const HUB_ID = /^[A-Za-z0-9-]{1,64}(\.[0-9]{1,2})?$/;

const STEP_NAME = {
  warmup: 'Warm-up', interval: 'Interval', recovery: 'Recovery', rest: 'Rest', cooldown: 'Cool-down', other: 'Step',
};
// Only to estimate a step's time when it has none (as Training Hub's builder does).
const DEFAULT_KPH = 25;
const LAP_GUESS_SEC = 300;

class WorkoutsError extends Error {
  constructor(status, code) {
    super(code);
    this.status = status;
    this.code = code;
  }
}

// ---- HR zones ----

/**
 * Zones 1–5 in bpm from Garmin's zone floors: zone n runs from its floor to one below the next
 * floor, zone 5 to the max. Prefers the cycling zones when Garmin has a set of its own for them.
 */
function zonesFromGarmin(list) {
  if (!Array.isArray(list)) return null;
  const pick = list.find((z) => z && z.sport === 'CYCLING') || list.find((z) => z && z.sport === 'DEFAULT') || list[0];
  if (!pick) return null;
  const floors = [1, 2, 3, 4, 5].map((n) => Number(pick[`zone${n}Floor`]));
  const max = Number(pick.maxHeartRateUsed);
  if (floors.some((f) => !(f > 0)) || !(max > floors[4])) return null;
  for (let i = 1; i < 5; i++) if (!(floors[i] > floors[i - 1])) return null;
  return floors.map((low, i) => ({ zone: i + 1, low, high: i < 4 ? floors[i + 1] - 1 : max }));
}

/** Garmin's default zones (50/60/70/80/90 % of max) when its own aren't available. */
function zonesFromMax(maxHr) {
  const max = Number(maxHr) > 100 ? Number(maxHr) : 190;
  const floors = [0.5, 0.6, 0.7, 0.8, 0.9].map((p) => Math.round(max * p));
  return floors.map((low, i) => ({ zone: i + 1, low, high: i < 4 ? floors[i + 1] - 1 : max }));
}

// ---- Training Hub workouts → the common format ----

function duration(length) {
  if (length && length.by === 'time') return { kind: 'time', seconds: Math.round(Number(length.seconds)) };
  if (length && length.by === 'distance') return { kind: 'distance', meters: Number(length.meters) };
  return { kind: 'lapButton' };
}

function target(t, zones) {
  switch (t && t.kind) {
    case 'hrZone': {
      const z = zones.find((x) => x.zone === Number(t.zone));
      return z ? { kind: 'hrZone', zone: z.zone, low: z.low, high: z.high } : { kind: 'none' };
    }
    case 'hr': return { kind: 'hrRange', low: Number(t.min), high: Number(t.max) };
    case 'cadence': return { kind: 'cadence', low: Number(t.min), high: Number(t.max) };
    case 'speed': return { kind: 'speed', low: Number(t.minKph), high: Number(t.maxKph) };
    case 'power': return { kind: 'power', low: Number(t.min), high: Number(t.max) };
    default: return { kind: 'none' };   // open (and pace, which isn't a bike target)
  }
}

function hubStep(s, zones) {
  const type = Object.hasOwn(STEP_NAME, s.type) && s.type !== 'other' ? s.type : 'interval';
  const step = { type, name: STEP_NAME[type], duration: duration(s.length), target: target(s.target, zones) };
  if (typeof s.note === 'string' && s.note.trim()) step.notes = s.note.trim();
  return step;
}

function hubSteps(items, zones) {
  return (Array.isArray(items) ? items : []).map((i) => (i && i.type === 'repeat'
    ? { type: 'repeat', count: Math.round(Number(i.times)) || 1, steps: (i.steps || []).map((s) => hubStep(s, zones)) }
    : hubStep(i || {}, zones)));
}

/** Steps with repeats expanded, in the order they're ridden. */
function flatten(steps) {
  const out = [];
  for (const s of steps) {
    if (s.type === 'repeat') for (let n = 0; n < s.count; n++) out.push(...flatten(s.steps));
    else out.push(s);
  }
  return out;
}

/** Total time: exact for timed steps, estimated for the rest (distance at the target speed or 25 km/h). */
function totals(steps) {
  let seconds = 0;
  let estimate = false;
  const flat = flatten(steps);
  for (const s of flat) {
    const d = s.duration;
    if (d.kind === 'time') { seconds += d.seconds; continue; }
    estimate = true;
    if (d.kind === 'distance') {
      const kph = s.target.kind === 'speed' ? (s.target.low + s.target.high) / 2 : DEFAULT_KPH;
      seconds += d.meters / (kph / 3.6);
    } else {
      seconds += LAP_GUESS_SEC;
    }
  }
  return { totalSeconds: Math.round(seconds), totalIsEstimate: estimate, stepCount: flat.length };
}

/**
 * A Training Hub template's bike legs, each as a workout: one leg keeps the workout's name and
 * id; a brick's bike leg is "<name> (bike)" (two bike legs: "(bike 1)", "(bike 2)", ids with .n).
 */
function hubWorkouts(template, zones) {
  const legs = Array.isArray(template && template.legs) ? template.legs : [];
  const bikeLegs = legs.map((leg, index) => ({ leg, index })).filter(({ leg }) => leg && leg.sport === 'bike');
  if (!template || !template.id || !bikeLegs.length) return [];
  const brick = legs.length > 1;
  return bikeLegs.map(({ leg, index }, n) => {
    const native = bikeLegs.length > 1 ? `${template.id}.${index}` : String(template.id);
    const suffix = !brick ? '' : bikeLegs.length > 1 ? ` (bike ${n + 1})` : ' (bike)';
    const steps = hubSteps(leg.items, zones.zones);
    return {
      id: `hub-${native}`,
      source: 'hub',
      name: `${String(template.name || 'Workout')}${suffix}`,
      sport: 'cycling',
      updatedAt: template.updatedAt || template.createdAt || null,
      ...totals(steps),
      hrZones: zones,
      steps,
    };
  });
}

function summary(w) {
  const { id, source, name, sport, updatedAt, totalSeconds, totalIsEstimate, stepCount } = w;
  return { id, source, name, sport, updatedAt, totalSeconds, totalIsEstimate, stepCount };
}

/**
 * The workouts endpoints. `handle(req, url)` resolves to { status, json }.
 * `readFile` is for tests (path → Buffer, throws like fs.readFileSync).
 */
function createWorkouts(config, { readFile = fs.readFileSync } = {}) {
  const dataDir = config.trainingHubData;

  function hrZones() {
    try {
      const perf = JSON.parse(zlib.gunzipSync(readFile(path.join(dataDir, 'garmin', 'raw', 'performance.json.gz'))).toString('utf8'));
      const zones = zonesFromGarmin(perf && perf.endpoints && perf.endpoints.hrZones);
      if (zones) return { from: 'garmin', zones };
    } catch { /* fall back below */ }
    let maxHr = null;
    try {
      const settings = JSON.parse(readFile(path.join(dataDir, 'training-settings.json')).toString('utf8'));
      maxHr = settings && settings.loadParams && settings.loadParams.maxHr;
    } catch { /* default max */ }
    return { from: 'max', zones: zonesFromMax(maxHr) };
  }

  function hubTemplates() {
    let text;
    try {
      text = readFile(path.join(dataDir, 'workouts.json')).toString('utf8');
    } catch (e) {
      if (e && e.code === 'ENOENT') return [];   // nothing saved yet
      throw new WorkoutsError(503, 'hub_unreadable');
    }
    let all;
    try { all = JSON.parse(text); } catch { throw new WorkoutsError(503, 'hub_unreadable'); }
    if (!Array.isArray(all)) throw new WorkoutsError(503, 'hub_unreadable');
    return all;
  }

  function hubAll() {
    const zones = hrZones();
    return hubTemplates().flatMap((t) => hubWorkouts(t, zones));
  }

  function list(source) {
    if (source !== 'hub') throw new WorkoutsError(404, 'source_not_available');
    const workouts = hubAll().map(summary)
      .sort((a, b) => String(b.updatedAt || '').localeCompare(String(a.updatedAt || '')));
    return { status: 200, json: { source, stale: false, workouts } };
  }

  function one(source, id) {
    if (source !== 'hub') throw new WorkoutsError(404, 'source_not_available');
    const native = id.startsWith('hub-') ? id.slice(4) : id;
    if (!HUB_ID.test(native)) throw new WorkoutsError(400, 'bad_workout_id');
    const found = hubAll().find((w) => w.id === `hub-${native}`);
    if (!found) throw new WorkoutsError(404, 'not_found');
    return { status: 200, json: found };
  }

  function health() {
    const configured = isRoutesConfigured(config);
    const zones = hrZones();
    try {
      const count = hubAll().length;
      return { status: 200, json: { ok: configured, configured, hub: { ok: true, workouts: count }, hrZones: zones.from } };
    } catch (e) {
      const code = e instanceof WorkoutsError ? e.code : 'error';
      return { status: 200, json: { ok: false, configured, hub: { ok: false, error: code }, hrZones: zones.from } };
    }
  }

  /** `url.pathname` is WORKOUTS_BASE or starts with WORKOUTS_BASE + '/'. */
  async function handle(req, url) {
    const route = url.pathname.slice(WORKOUTS_BASE.length).replace(/\/$/, '');
    if (req.method !== 'GET') return { status: 405, json: { error: 'method_not_allowed' } };
    if (route === '/health') return health();

    const detail = /^\/([a-z]+)\/([^/]+)$/.exec(route);
    if (route !== '' && !detail) return { status: 404, json: { error: 'not_found' } };
    if (!isRoutesConfigured(config)) return { status: 503, json: { error: 'not_configured' } };
    if (!isAppKey(req.headers.authorization, config)) return { status: 401, json: { error: 'unauthorized' } };

    const source = detail ? detail[1] : (url.searchParams.get('source') || 'hub');
    if (!SOURCES.includes(source)) return { status: 400, json: { error: 'unknown_source' } };
    try {
      return detail ? one(source, decodeURIComponent(detail[2])) : list(source);
    } catch (e) {
      if (!(e instanceof WorkoutsError)) throw e;
      return { status: e.status, json: { error: e.code } };
    }
  }

  return { handle };
}

module.exports = {
  WORKOUTS_BASE, createWorkouts, hubWorkouts, zonesFromGarmin, zonesFromMax, flatten, totals,
};
