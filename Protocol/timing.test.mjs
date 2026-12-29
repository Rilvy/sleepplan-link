import test from 'node:test';
import assert from 'node:assert/strict';
import { validPlanTiming, validLinkTiming, MIN_UPDATE_END_LEAD_SECONDS } from './sleepplan-timing.mjs';
import { cleanCommand } from './sleepplan-protocol.mjs';
import { SleepPlanService } from './sleepplan-service.mjs';
import { getSleepContext } from './sleepplan-context.mjs';

const commandID = '00000000-0000-4000-8000-000000000001';
const planID = '00000000-0000-4000-8000-000000000002';
const revision = '00000000-0000-4000-8000-000000000003';
const command = (duration = 60, allowance = 180) => ({ command_id: commandID,
  action: 'commit_sleep_plan', start: 1060, end: 1060 + duration, allowance_seconds: allowance });
function fixture() {
  let now = 1000000;
  const sent = [];
  const service = new SleepPlanService({ connected: () => true, send: (_, value) => sent.push(value), now: () => now });
  service.bind({ id: 'simulated-pair', endsAt: 2000000, revoked: false });
  return { service, sent, at: value => { now = value * 1000; } };
}

test('60/120-second plans and 1/3/5/10/15-minute suggestions pass; 59 seconds fails', () => {
  for (const duration of [60, 120]) for (const allowance of [60, 180, 300, 600, 900, 86340]) {
    const value = command(duration, allowance);
    assert.ok(validPlanTiming(value));
    assert.ok(validLinkTiming(value, 1000));
    assert.deepEqual(cleanCommand(value), value);
    const { service } = fixture();
    assert.equal(service.submit(service.session.id, value).code, 202);
  }
  for (const value of [command(59), command(60, 59), command(86341), command(60, 86341)]) {
    assert.equal(validPlanTiming(value), false);
    assert.equal(cleanCommand(value), null);
    const { service } = fixture();
    assert.equal(service.submit(service.session.id, value).code, 400);
  }
  assert.equal(validLinkTiming({ ...command(), start: 1000, end: 1060 }, 1000), false);
});

test('prestart update confirms again; running update preserves start with an inclusive 10-second future boundary', () => {
  const previous = { start: 1000, end: 1300 };
  const edit = { ...command(), action: 'update_sleep_plan', plan_id: planID, revision,
    start: previous.start, end: 1080 };
  assert.equal(MIN_UPDATE_END_LEAD_SECONDS, 10);
  assert.ok(validLinkTiming(edit, 1070, previous));
  assert.equal(validLinkTiming({ ...edit, end: 1079.99 }, 1070, previous), false);
  assert.equal(validLinkTiming({ ...edit, end: 1070 }, 1070, previous), false);
  assert.equal(validLinkTiming({ ...edit, start: 1001 }, 1070, previous), false);
  assert.equal(validLinkTiming({ ...edit, end: 1400 }, 1300, previous), false);
  assert.equal(validLinkTiming({ ...edit, start: 990, end: 1050 }, 990, previous), false);
  const { service, at } = fixture();
  at(1070);
  service.acceptStatus({ phase: 'scheduled', applied_phase: 'idle', selection_saved: false,
    observed_at: 1070, plan_id: planID, revision, start: 1000, end: 1300, allowance_seconds: 180 }, service.session.id);
  assert.equal(service.submit(service.session.id, { ...edit, end: 1079 }).code, 400);
  assert.equal(service.submit(service.session.id, edit).code, 202);
  const context = getSleepContext(service.status(), service.session.id, 1070);
  assert.equal(context.reason_codes.includes('plan_state_incomplete'), false);
});
