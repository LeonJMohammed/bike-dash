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
//   garmin  Garmin Connect's workout library, through Training Hub's Garmin helper
//           (race-tracker/garmin/bike_workouts.py, its venv and its sign-in); the phone never
//           talks to Garmin. Cycling workouts only (a multisport one gives its bike segment,
//           "<name> (bike)"). Every good answer is cached in pc-data/workouts-cache, so when
//           Garmin fails the last good one comes back with stale: true instead of an error.
//
//   GET /bike-dash/workouts/garmin/scheduled?date=YYYY-MM-DD   Authorization: Bearer <app key>
//       -> { source: "garmin", date, stale, workouts: [summary + scheduledFrom] }: the Garmin
//          calendar's bike workouts that day, including an adaptive plan's (Garmin Coach).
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

const { execFile } = require('child_process');
const fs = require('fs');
const path = require('path');
const zlib = require('zlib');
const { isRoutesConfigured, isAppKey } = require('./strava-routes');

const WORKOUTS_BASE = '/bike-dash/workouts';
const SOURCES = ['hub', 'garmin'];
const HUB_ID = /^[A-Za-z0-9-]{1,64}(\.[0-9]{1,2})?$/;
const GARMIN_ID = /^[0-9]{1,20}$/;
const GARMIN_TIMEOUT_MS = 90_000;

/**
 * Runs Training Hub's Garmin helper (race-tracker/garmin/bike_workouts.py, in its own venv,
 * with the sign-in Training Hub keeps) and resolves to its one JSON line.
 */
function defaultRunGarmin(config) {
  return (args) => new Promise((resolve) => {
    execFile(config.garminPython, ['-I', config.garminScript, ...args],
      { timeout: GARMIN_TIMEOUT_MS, windowsHide: true, maxBuffer: 8 * 1024 * 1024 },
      (error, stdout) => {
        try { resolve(JSON.parse(String(stdout).trim().split(/\r?\n/).pop())); } catch { resolve({ ok: false, error: error ? 'helper_failed' : 'bad_reply' }); }
      });
  });
}

/** The last good Garmin answers, one JSON file each, so a Garmin problem serves them as stale. */
function fileCache(dir) {
  const file = (key) => path.join(dir, `${key.replace(/[^A-Za-z0-9-]/g, '_')}.json`);
  return {
    read(key) {
      try { return JSON.parse(fs.readFileSync(file(key), 'utf8')).value; } catch { return undefined; }
    },
    write(key, value) {
      try {
        fs.mkdirSync(dir, { recursive: true });
        fs.writeFileSync(file(key) + '.tmp', JSON.stringify({ at: new Date().toISOString(), value }));
        fs.renameSync(file(key) + '.tmp', file(key));
      } catch { /* a cache that can't be written only loses the stale copy */ }
    },
  };
}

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

// ---- Garmin Connect workouts → the common format ----

const GARMIN_STEP_TYPES = ['warmup', 'interval', 'recovery', 'rest', 'cooldown', 'other'];

/** Garmin's end condition → a duration. Anything Bike Dash can't measure (calories, power) is open. */
function garminDuration(s) {
  const key = String((s.endCondition && s.endCondition.conditionTypeKey) || '');
  const value = Number(s.endConditionValue);
  if ((key === 'time' || key === 'fixed.rest') && value > 0) return { kind: 'time', seconds: Math.round(value) };
  if (key === 'distance' && value > 0) return { kind: 'distance', meters: value };
  if (key === 'heart.rate' && value > 0) {
    // Garmin keeps a "<" or ">" alongside; without one, "until it drops below" is the common use.
    const compare = String(s.endConditionCompare || '').toLowerCase();
    return { kind: compare === 'gt' || compare === '>' ? 'hrAbove' : 'hrBelow', bpm: Math.round(value) };
  }
  return { kind: 'lapButton' };
}

/** Garmin's target (or secondary target, with `prefix` "secondary") → a target. */
function garminTarget(s, zones, prefix = '') {
  const type = s[prefix ? 'secondaryTargetType' : 'targetType'];
  const key = String((type && type.workoutTargetTypeKey) || 'no.target');
  const one = Number(s[prefix ? 'secondaryTargetValueOne' : 'targetValueOne']);
  const two = Number(s[prefix ? 'secondaryTargetValueTwo' : 'targetValueTwo']);
  const zone = Number(s[prefix ? 'secondaryZoneNumber' : 'zoneNumber']);
  const low = Math.min(one, two), high = Math.max(one, two);
  const hasRange = one > 0 && two > 0;
  switch (key) {
    case 'heart.rate.zone': {
      if (zone >= 1 && zone <= 5) {
        const z = zones.find((x) => x.zone === zone);
        if (z) return { kind: 'hrZone', zone, low: z.low, high: z.high };
      }
      return hasRange ? { kind: 'hrRange', low: Math.round(low), high: Math.round(high) } : { kind: 'none' };
    }
    case 'cadence':
    case 'cadence.zone':
      return hasRange ? { kind: 'cadence', low: Math.round(low), high: Math.round(high) } : { kind: 'none' };
    case 'speed.zone':
    case 'pace.zone':
      // Garmin keeps speed in m/s.
      return hasRange ? { kind: 'speed', low: Math.round(low * 36) / 10, high: Math.round(high * 36) / 10 } : { kind: 'none' };
    case 'power.zone':
      return hasRange ? { kind: 'power', low: Math.round(low), high: Math.round(high) } : { kind: 'none' };
    default:
      return { kind: 'none' };
  }
}

function garminSteps(steps, zones) {
  return (Array.isArray(steps) ? steps : [])
    .slice()
    .sort((a, b) => Number(a.stepOrder) - Number(b.stepOrder))
    .map((s) => {
      if (s.type === 'RepeatGroupDTO' || (s.stepType && s.stepType.stepTypeKey === 'repeat')) {
        return { type: 'repeat', count: Math.max(1, Math.round(Number(s.numberOfIterations) || 1)), steps: garminSteps(s.workoutSteps, zones) };
      }
      const key = String((s.stepType && s.stepType.stepTypeKey) || 'other');
      const type = GARMIN_STEP_TYPES.includes(key) ? key : 'other';
      const step = { type, name: STEP_NAME[type], duration: garminDuration(s), target: garminTarget(s, zones) };
      const secondary = garminTarget(s, zones, 'secondary');
      if (secondary.kind !== 'none') step.secondaryTarget = secondary;
      if (typeof s.description === 'string' && s.description.trim()) step.notes = s.description.trim();
      return step;
    });
}

/**
 * A Garmin Connect workout as the common format: its cycling segment. A multisport workout
 * (a brick) gives its bike segment, "<name> (bike)"; one without a bike segment gives nothing.
 */
function garminWorkout(detail, zones) {
  if (!detail || !detail.workoutId) return null;
  const segments = Array.isArray(detail.workoutSegments) ? detail.workoutSegments : [];
  const sportOf = (x) => String((x && x.sportType && x.sportType.sportTypeKey) || '').toLowerCase();
  const bike = segments.filter((s) => sportOf(s) === 'cycling' || (!sportOf(s) && sportOf(detail) === 'cycling'));
  if (!bike.length) return null;
  const steps = garminSteps(bike.flatMap((s) => s.workoutSteps || []), zones.zones);
  const multi = sportOf(detail) === 'multi_sport' || segments.length > bike.length;
  return {
    id: `garmin-${detail.workoutId}`,
    source: 'garmin',
    name: `${String(detail.workoutName || 'Workout')}${multi ? ' (bike)' : ''}`,
    sport: 'cycling',
    updatedAt: detail.updatedDate || detail.createdDate || null,
    ...totals(steps),
    hrZones: zones,
    steps,
  };
}

function summary(w) {
  const { id, source, name, sport, updatedAt, totalSeconds, totalIsEstimate, stepCount } = w;
  return { id, source, name, sport, updatedAt, totalSeconds, totalIsEstimate, stepCount };
}

/**
 * The workouts endpoints. `handle(req, url)` resolves to { status, json }.
 * `readFile` is for tests (path → Buffer, throws like fs.readFileSync).
 */
function createWorkouts(config, { readFile = fs.readFileSync, runGarmin = defaultRunGarmin(config), cache = fileCache(config.cacheDir) } = {}) {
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

  const newestFirst = (a, b) => String(b.updatedAt || '').localeCompare(String(a.updatedAt || ''));

  /**
   * Runs the Garmin helper. A good answer is cached; when Garmin fails (sign-in expired,
   * no connection), the last good answer comes back with stale: true instead of an error.
   */
  async function garmin(args, cacheKey, shape) {
    let out;
    try {
      out = await runGarmin(args);
    } catch {
      out = { ok: false, error: 'helper_failed' };
    }
    if (out && out.ok) {
      const value = shape(out);
      cache.write(cacheKey, value);
      return { value, stale: false };
    }
    const cached = cache.read(cacheKey);
    if (cached !== undefined) return { value: cached, stale: true };
    throw new WorkoutsError(503, out && out.needsLogin ? 'garmin_login' : 'garmin_unavailable');
  }

  async function garminList() {
    const { value, stale } = await garmin(['list'], 'garmin-list', (out) => (out.workouts || []).map((w) => ({
      id: `garmin-${w.workoutId}`,
      source: 'garmin',
      name: `${String(w.workoutName || 'Workout')}${w.sportTypeKey === 'multi_sport' ? ' (bike)' : ''}`,
      sport: 'cycling',
      updatedAt: w.updatedDate || null,
      totalSeconds: Number(w.estimatedDurationInSecs) || null,
      totalIsEstimate: true,
      stepCount: null,
    })));
    return { status: 200, json: { source: 'garmin', stale, workouts: value.slice().sort(newestFirst) } };
  }

  async function garminOne(native) {
    if (!GARMIN_ID.test(native)) throw new WorkoutsError(400, 'bad_workout_id');
    const zones = hrZones();
    const { value, stale } = await garmin(['get', native], `garmin-${native}`, (out) => garminWorkout(out.workout, zones));
    if (!value) throw new WorkoutsError(404, 'not_found');   // no bike segment
    return { value, stale };
  }

  /** The Garmin calendar's bike workouts on a day (adaptive plans' too). */
  async function garminScheduled(day) {
    if (!/^\d{4}-\d{2}-\d{2}$/.test(day || '')) throw new WorkoutsError(400, 'bad_date');
    const { value: items, stale } = await garmin(['scheduled', day], `garmin-scheduled-${day}`, (out) => out.items || []);
    const workouts = [];
    let anyStale = stale;
    for (const item of items) {
      if (!['cycling', 'multi_sport', ''].includes(String(item.sportTypeKey || ''))) continue;
      try {
        const one = await garminOne(String(item.workoutId));
        anyStale = anyStale || one.stale;
        workouts.push({ ...summary(one.value), scheduledFrom: item.from || 'calendar' });
      } catch (e) {
        if (!(e instanceof WorkoutsError) || e.status !== 404) throw e;
      }
    }
    return { status: 200, json: { source: 'garmin', date: day, stale: anyStale, workouts } };
  }

  async function list(source) {
    if (source === 'garmin') return garminList();
    const workouts = hubAll().map(summary).sort(newestFirst);
    return { status: 200, json: { source, stale: false, workouts } };
  }

  async function one(source, id) {
    if (source === 'garmin') {
      const { value, stale } = await garminOne(id.startsWith('garmin-') ? id.slice(7) : id);
      return { status: 200, json: { ...value, stale } };
    }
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
      if (route === '/garmin/scheduled') return await garminScheduled(url.searchParams.get('date'));
      return detail ? await one(source, decodeURIComponent(detail[2])) : await list(source);
    } catch (e) {
      if (!(e instanceof WorkoutsError)) throw e;
      return { status: e.status, json: { error: e.code } };
    }
  }

  return { handle };
}

module.exports = {
  WORKOUTS_BASE, createWorkouts, hubWorkouts, garminWorkout, zonesFromGarmin, zonesFromMax, flatten, totals,
};
