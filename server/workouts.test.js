// node --test server/workouts.test.js   (no disk: Training Hub's files are a fake readFile)
'use strict';

const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const path = require('node:path');
const test = require('node:test');
const zlib = require('node:zlib');
const routes = require('./strava-routes');
const workouts = require('./workouts');

const key = crypto.randomBytes(32);
const config = { key, raceTrackerSecret: 'rt-secret', routesKeyId: 'kid-1', trainingHubData: '/hub/data' };
const appKey = routes.mintAppKey(config);

const GARMIN_ZONES = [{ sport: 'DEFAULT', zone1Floor: 102, zone2Floor: 124, zone3Floor: 143, zone4Floor: 165, zone5Floor: 184, maxHeartRateUsed: 206 }];

const SWEET_SPOT = {
  id: '11111111-aaaa-bbbb-cccc-222222222222', name: '3x8 min sweet spot', createdAt: '2026-12-06T10:00:00Z', updatedAt: '2026-12-07T10:00:00Z',
  legs: [{ sport: 'bike', items: [
    { id: 'a', type: 'warmup', length: { by: 'time', seconds: 600 }, target: { kind: 'hrZone', zone: 2 }, note: 'Easy spin' },
    { id: 'r', type: 'repeat', times: 3, steps: [
      { id: 'b', type: 'interval', length: { by: 'time', seconds: 480 }, target: { kind: 'cadence', min: 85, max: 95 } },
      { id: 'c', type: 'recovery', length: { by: 'time', seconds: 240 }, target: { kind: 'open' } },
    ] },
    { id: 'd', type: 'cooldown', length: { by: 'lap' }, target: { kind: 'open' } },
  ] }],
};
const BRICK = {
  id: '33333333-aaaa-bbbb-cccc-444444444444', name: 'Brick: bike 20 km + run 5 km', updatedAt: '2026-11-27T20:07:00Z',
  legs: [
    { sport: 'bike', items: [{ id: 'e', type: 'interval', length: { by: 'distance', meters: 20000 }, target: { kind: 'speed', minKph: 28, maxKph: 32 } }] },
    { sport: 'run', items: [{ id: 'f', type: 'interval', length: { by: 'distance', meters: 5000 }, target: { kind: 'hrZone', zone: 3 } }] },
  ],
};
const RUN = { id: '55555555-aaaa-bbbb-cccc-666666666666', name: 'Tempo run', updatedAt: '2026-12-01T06:00:00Z',
  legs: [{ sport: 'run', items: [{ id: 'g', type: 'interval', length: { by: 'time', seconds: 1200 }, target: { kind: 'hrZone', zone: 4 } }] }] };

/** A fake Training Hub data folder: `files` maps names under data/ to contents (Buffer or JSON). */
function hub(files) {
  return (p) => {
    const rel = path.relative(config.trainingHubData, p).split(path.sep).join('/');
    if (!(rel in files)) throw Object.assign(new Error('ENOENT'), { code: 'ENOENT' });
    const v = files[rel];
    return Buffer.isBuffer(v) ? v : Buffer.from(typeof v === 'string' ? v : JSON.stringify(v));
  };
}

const perf = (hrZones) => zlib.gzipSync(JSON.stringify({ endpoints: { hrZones } }));

function get(api, pathAndQuery, auth = `Bearer ${appKey}`) {
  const url = new URL(pathAndQuery, 'http://localhost');
  return api.handle({ method: 'GET', headers: auth ? { authorization: auth } : {} }, url);
}

const standard = () => workouts.createWorkouts(config, { readFile: hub({
  'workouts.json': [SWEET_SPOT, BRICK, RUN],
  'garmin/raw/performance.json.gz': perf(GARMIN_ZONES),
}) });

test('the list has the bike workouts, newest first, with totals; runs are left out', async () => {
  const out = await get(standard(), '/bike-dash/workouts?source=hub');
  assert.equal(out.status, 200);
  assert.equal(out.json.source, 'hub');
  assert.equal(out.json.stale, false);
  assert.deepEqual(out.json.workouts.map((w) => w.name), ['3x8 min sweet spot', 'Brick: bike 20 km + run 5 km (bike)']);
  const [sweet, brick] = out.json.workouts;
  assert.equal(sweet.id, 'hub-11111111-aaaa-bbbb-cccc-222222222222');
  assert.equal(sweet.sport, 'cycling');
  assert.equal(sweet.stepCount, 8);                       // warm-up, 3 × 2, cool-down
  assert.equal(sweet.totalSeconds, 600 + 3 * 720 + 300);  // the lap-button cool-down is a 5-minute guess
  assert.equal(sweet.totalIsEstimate, true);
  assert.equal(sweet.steps, undefined, 'the list has no steps');
  assert.equal(brick.totalSeconds, 2400);                 // 20 km at 30 km/h
  // No source given: Training Hub.
  assert.deepEqual((await get(standard(), '/bike-dash/workouts')).json.workouts.length, 2);
});

test('one workout comes back in the common format, HR zones in bpm from Garmin', async () => {
  const out = await get(standard(), '/bike-dash/workouts/hub/11111111-aaaa-bbbb-cccc-222222222222');
  assert.equal(out.status, 200);
  const w = out.json;
  assert.equal(w.hrZones.from, 'garmin');
  assert.deepEqual(w.hrZones.zones[1], { zone: 2, low: 124, high: 142 });
  assert.deepEqual(w.hrZones.zones[4], { zone: 5, low: 184, high: 206 });
  assert.deepEqual(w.steps[0], {
    type: 'warmup', name: 'Warm-up', duration: { kind: 'time', seconds: 600 },
    target: { kind: 'hrZone', zone: 2, low: 124, high: 142 }, notes: 'Easy spin',
  });
  assert.equal(w.steps[1].type, 'repeat');
  assert.equal(w.steps[1].count, 3);
  assert.deepEqual(w.steps[1].steps[0].target, { kind: 'cadence', low: 85, high: 95 });
  assert.deepEqual(w.steps[1].steps[1].target, { kind: 'none' });
  assert.deepEqual(w.steps[2].duration, { kind: 'lapButton' });
  assert.equal(w.steps[2].name, 'Cool-down');
  // The full id works too.
  const again = await get(standard(), '/bike-dash/workouts/hub/hub-11111111-aaaa-bbbb-cccc-222222222222');
  assert.deepEqual(again.json, w);
});

test('a brick gives only its bike leg', async () => {
  const out = await get(standard(), '/bike-dash/workouts/hub/33333333-aaaa-bbbb-cccc-444444444444');
  assert.equal(out.json.name, 'Brick: bike 20 km + run 5 km (bike)');
  assert.equal(out.json.steps.length, 1);
  assert.deepEqual(out.json.steps[0].duration, { kind: 'distance', meters: 20000 });
  assert.deepEqual(out.json.steps[0].target, { kind: 'speed', low: 28, high: 32 });
  // A run-only workout isn't there.
  assert.equal((await get(standard(), '/bike-dash/workouts/hub/55555555-aaaa-bbbb-cccc-666666666666')).status, 404);
});

test('a brick with two bike legs gives both, numbered', () => {
  const zones = { from: 'max', zones: workouts.zonesFromMax(190) };
  const t = { id: 'abc', name: 'Duathlon practice', legs: [
    { sport: 'bike', items: [] }, { sport: 'run', items: [] }, { sport: 'bike', items: [] }] };
  assert.deepEqual(workouts.hubWorkouts(t, zones).map((w) => [w.id, w.name]),
    [['hub-abc.0', 'Duathlon practice (bike 1)'], ['hub-abc.2', 'Duathlon practice (bike 2)']]);
});

test('without Garmin zones, the zones come from the max heart rate', async () => {
  const api = workouts.createWorkouts(config, { readFile: hub({
    'workouts.json': [SWEET_SPOT], 'training-settings.json': { loadParams: { maxHr: 200 } },
  }) });
  const w = (await get(api, '/bike-dash/workouts/hub/11111111-aaaa-bbbb-cccc-222222222222')).json;
  assert.equal(w.hrZones.from, 'max');
  assert.deepEqual(w.steps[0].target, { kind: 'hrZone', zone: 2, low: 120, high: 139 });
  // Garmin's cycling zones win over its default ones.
  const cycling = { ...GARMIN_ZONES[0], sport: 'CYCLING', zone2Floor: 120 };
  assert.equal(workouts.zonesFromGarmin([GARMIN_ZONES[0], cycling])[1].low, 120);
  assert.equal(workouts.zonesFromGarmin([{ sport: 'DEFAULT', zone1Floor: 0 }]), null);
});

test('nothing saved yet is an empty list; a broken file is 503', async () => {
  const empty = workouts.createWorkouts(config, { readFile: hub({}) });
  assert.deepEqual((await get(empty, '/bike-dash/workouts?source=hub')).json.workouts, []);
  const broken = workouts.createWorkouts(config, { readFile: hub({ 'workouts.json': '{"half' }) });
  const out = await get(broken, '/bike-dash/workouts?source=hub');
  assert.equal(out.status, 503);
  assert.equal(out.json.error, 'hub_unreadable');
});

test('only the app key gets in; health needs none', async () => {
  assert.equal((await get(standard(), '/bike-dash/workouts?source=hub', null)).status, 401);
  assert.equal((await get(standard(), '/bike-dash/workouts?source=hub', 'Bearer v1.nope')).status, 401);
  const health = await get(standard(), '/bike-dash/workouts/health', null);
  assert.deepEqual(health.json, { ok: true, configured: true, hub: { ok: true, workouts: 2 }, hrZones: 'garmin' });
  const unconfigured = workouts.createWorkouts({ ...config, routesKeyId: '' }, { readFile: hub({}) });
  assert.equal((await get(unconfigured, '/bike-dash/workouts?source=hub')).status, 503);
});

// ---- Garmin Connect ----

const step = (order, type, end, value, target = {}, extra = {}) => ({
  type: 'ExecutableStepDTO', stepOrder: order, stepType: { stepTypeKey: type },
  endCondition: { conditionTypeKey: end }, endConditionValue: value,
  targetType: { workoutTargetTypeKey: target.key || 'no.target' },
  targetValueOne: target.one ?? null, targetValueTwo: target.two ?? null, zoneNumber: target.zone ?? null,
  ...extra,
});

const GARMIN_SWEET_SPOT = {
  workoutId: 1800000001, workoutName: 'Garmin sweet spot', updatedDate: '2026-12-06T09:00:00.0',
  sportType: { sportTypeKey: 'cycling' },
  workoutSegments: [{ segmentOrder: 1, sportType: { sportTypeKey: 'cycling' }, workoutSteps: [
    step(1, 'warmup', 'time', 600, { key: 'heart.rate.zone', zone: 2 }, { description: 'Easy spin' }),
    { type: 'RepeatGroupDTO', stepOrder: 2, stepType: { stepTypeKey: 'repeat' }, numberOfIterations: 3, workoutSteps: [
      step(3, 'interval', 'time', 480, { key: 'cadence', one: 85, two: 95 },
        { secondaryTargetType: { workoutTargetTypeKey: 'heart.rate.zone' }, secondaryZoneNumber: 3 }),
      step(4, 'recovery', 'time', 240),
    ] },
    step(5, 'interval', 'distance', 5000, { key: 'speed.zone', one: 8.0, two: 9.0 }),
    step(6, 'recovery', 'heart.rate', 120, {}, { endConditionCompare: 'lt' }),
    step(7, 'cooldown', 'lap.button', null, { key: 'power.zone', one: 150, two: 180 }),
  ] }],
};

const GARMIN_BRICK = {
  workoutId: 1800000002, workoutName: 'Garmin brick', updatedDate: '2026-12-05T09:00:00.0', sportType: { sportTypeKey: 'multi_sport' },
  workoutSegments: [
    { segmentOrder: 1, sportType: { sportTypeKey: 'cycling' }, workoutSteps: [step(1, 'interval', 'distance', 20000)] },
    { segmentOrder: 2, sportType: { sportTypeKey: 'running' }, workoutSteps: [step(2, 'interval', 'distance', 5000)] },
  ],
};

/** A fake Garmin helper: `answers` maps "list" / "get <id>" / "scheduled <date>" to replies. */
function garminWorld(answers, cacheStore = new Map()) {
  const calls = [];
  const api = workouts.createWorkouts(config, {
    readFile: hub({ 'garmin/raw/performance.json.gz': perf(GARMIN_ZONES) }),
    runGarmin: async (args) => {
      calls.push(args.join(' '));
      const answer = answers[args.join(' ')];
      if (answer instanceof Error) throw answer;
      return answer || { ok: false, error: 'nope' };
    },
    cache: { read: (k) => cacheStore.get(k), write: (k, v) => cacheStore.set(k, v) },
  });
  return { api, calls, cacheStore };
}

test('Garmin workouts map to the common format, zones in bpm and speed in km/h', () => {
  const zones = { from: 'garmin', zones: workouts.zonesFromGarmin(GARMIN_ZONES) };
  const w = workouts.garminWorkout(GARMIN_SWEET_SPOT, zones);
  assert.equal(w.id, 'garmin-1800000001');
  assert.equal(w.source, 'garmin');
  assert.equal(w.stepCount, 10);   // warm-up, 3 × 2, distance, until HR, cool-down
  assert.deepEqual(w.steps[0], {
    type: 'warmup', name: 'Warm-up', duration: { kind: 'time', seconds: 600 },
    target: { kind: 'hrZone', zone: 2, low: 124, high: 142 }, notes: 'Easy spin',
  });
  assert.equal(w.steps[1].type, 'repeat');
  assert.equal(w.steps[1].count, 3);
  assert.deepEqual(w.steps[1].steps[0].target, { kind: 'cadence', low: 85, high: 95 });
  assert.deepEqual(w.steps[1].steps[0].secondaryTarget, { kind: 'hrZone', zone: 3, low: 143, high: 164 });
  assert.deepEqual(w.steps[2].duration, { kind: 'distance', meters: 5000 });
  assert.deepEqual(w.steps[2].target, { kind: 'speed', low: 28.8, high: 32.4 });
  assert.deepEqual(w.steps[3].duration, { kind: 'hrBelow', bpm: 120 });
  assert.deepEqual(w.steps[4].duration, { kind: 'lapButton' });
  assert.deepEqual(w.steps[4].target, { kind: 'power', low: 150, high: 180 });
  // A brick gives its bike segment only; a run gives nothing.
  const brick = workouts.garminWorkout(GARMIN_BRICK, zones);
  assert.equal(brick.name, 'Garmin brick (bike)');
  assert.deepEqual(brick.steps.map((s) => s.duration.meters), [20000]);
  const run = { ...GARMIN_BRICK, sportType: { sportTypeKey: 'running' }, workoutSegments: [GARMIN_BRICK.workoutSegments[1]] };
  assert.equal(workouts.garminWorkout(run, zones), null);
});

test('the Garmin list and one workout, then the cache when Garmin fails', async () => {
  const good = garminWorld({
    list: { ok: true, workouts: [
      { workoutId: 1800000002, workoutName: 'Garmin brick', sportTypeKey: 'multi_sport', updatedDate: '2026-12-05T09:00:00.0', estimatedDurationInSecs: 2880 },
      { workoutId: 1800000001, workoutName: 'Garmin sweet spot', sportTypeKey: 'cycling', updatedDate: '2026-12-06T09:00:00.0', estimatedDurationInSecs: 3000 },
    ] },
    'get 1800000001': { ok: true, workout: GARMIN_SWEET_SPOT },
  });
  const list = await get(good.api, '/bike-dash/workouts?source=garmin');
  assert.equal(list.status, 200);
  assert.equal(list.json.stale, false);
  assert.deepEqual(list.json.workouts.map((w) => w.name), ['Garmin sweet spot', 'Garmin brick (bike)']);
  assert.equal(list.json.workouts[0].totalSeconds, 3000);
  const one = await get(good.api, '/bike-dash/workouts/garmin/1800000001');
  assert.equal(one.status, 200);
  assert.equal(one.json.stale, false);
  assert.equal(one.json.updatedAt, list.json.workouts[0].updatedAt, 'the same date, so the phone keeps its copy');

  // Garmin's sign-in expires: the last good answers come back, marked stale.
  const failing = garminWorld({ list: { ok: false, needsLogin: true }, 'get 1800000001': new Error('timeout') }, good.cacheStore);
  const staleList = await get(failing.api, '/bike-dash/workouts?source=garmin');
  assert.equal(staleList.status, 200);
  assert.equal(staleList.json.stale, true);
  assert.equal(staleList.json.workouts.length, 2);
  const staleOne = await get(failing.api, '/bike-dash/workouts/garmin/garmin-1800000001');
  assert.equal(staleOne.json.stale, true);
  assert.equal(staleOne.json.name, 'Garmin sweet spot');
  // Nothing cached: the reason, not a guess.
  const empty = garminWorld({ list: { ok: false, needsLogin: true } });
  const out = await get(empty.api, '/bike-dash/workouts?source=garmin');
  assert.equal(out.status, 503);
  assert.equal(out.json.error, 'garmin_login');
});

test('today on the Garmin calendar: bike workouts only, plan ones marked', async () => {
  const world = garminWorld({
    'scheduled 2026-12-08': { ok: true, items: [
      { workoutId: 1800000001, title: 'Garmin sweet spot', sportTypeKey: 'cycling', from: 'calendar' },
      { workoutId: 1800000009, title: 'Tempo run', sportTypeKey: 'running', from: 'calendar' },
      { workoutId: 1800000002, title: 'Coach brick', sportTypeKey: '', from: 'plan' },
    ] },
    'get 1800000001': { ok: true, workout: GARMIN_SWEET_SPOT },
    'get 1800000002': { ok: true, workout: GARMIN_BRICK },
  });
  const out = await get(world.api, '/bike-dash/workouts/garmin/scheduled?date=2026-12-08');
  assert.equal(out.status, 200);
  assert.deepEqual(out.json.workouts.map((w) => [w.name, w.scheduledFrom]),
    [['Garmin sweet spot', 'calendar'], ['Garmin brick (bike)', 'plan']]);
  assert.ok(!world.calls.includes('get 1800000009'), 'the run is skipped without fetching it');
  assert.equal((await get(world.api, '/bike-dash/workouts/garmin/scheduled?date=tomorrow')).status, 400);
  assert.equal((await get(world.api, '/bike-dash/workouts/garmin/12ab')).status, 400);
});

test('unknown sources, bad ids and other methods', async () => {
  assert.equal((await get(standard(), '/bike-dash/workouts?source=strava')).status, 400);
  assert.equal((await get(standard(), '/bike-dash/workouts/hub/..%2F..%2Fsecret')).status, 400);
  assert.equal((await get(standard(), '/bike-dash/workouts/hub/a/b')).status, 404);
  const post = await standard().handle({ method: 'POST', headers: { authorization: `Bearer ${appKey}` } },
    new URL('http://localhost/bike-dash/workouts?source=hub'));
  assert.equal(post.status, 405);
});
