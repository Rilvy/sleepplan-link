import test from 'node:test';
import assert from 'node:assert/strict';
import { getSleepContext } from './sleepplan-context.mjs';
import { cleanCommand, cleanAck } from './sleepplan-protocol.mjs';
import { summarizeSleepHistory } from './sleep-history-summary.mjs';
import { mockPair, samplePlan, makeID, summary, instant } from './mock.mjs';

test('a queue entry is not a receipt, and receipt is not an applied restriction', () => {
  const {service, peer, queue, acknowledge} = mockPair();
  assert.equal(service.submit(peer, samplePlan()).body.command.state, 'queued');
  assert.equal(service.status().status, null);
  assert.ok(acknowledge(queue[0]));
  assert.equal(service.status().command.state, 'acknowledged');
  assert.equal(service.status().status.applied_phase, 'idle');
  assert.equal(service.status().status.selection_saved, false);
});

test('loss and retries preserve sequence, throttle, and reject changed arguments', () => {
  const {service, peer, queue, acknowledge, step, setOnline} = mockPair();
  setOnline(false);
  assert.equal(service.submit(peer, samplePlan()).body.command.state, 'offline');
  assert.equal(queue.length, 0);
  setOnline(true); step(1);
  assert.equal(service.submit(peer, samplePlan()).code, 200);
  assert.equal(queue.length, 1);
  assert.equal(service.submit(peer, {...samplePlan(), end: instant+500}).code, 409);
  assert.equal(service.submit(peer, {...samplePlan(), command_id: makeID(9)}).code, 409);
  step(3);
  assert.deepEqual(queue[0],queue[1]);
  assert.ok(acknowledge(queue[1]));
  const first = service.status().status_received_at;
  step(30);
  assert.ok(acknowledge(queue[0]));
  assert.equal(service.status().status_received_at,first);
  assert.equal(queue.length, 2);
});

test('freshness boundary, clock basis and session separation', () => {
  const {service, peer, queue, acknowledge} = mockPair();
  service.submit(peer,samplePlan()); acknowledge(queue[0]);
  const context = (pair, age) => getSleepContext(service.status(),pair,instant+age);
  assert.equal(context(peer,15).execution.stale,false);
  assert.equal(context(peer,15.01).attention,'verify');
  assert.equal(context(peer,-1).execution.stale,true);
  assert.equal(context('other',1).plan.plan_id,null);
  assert.equal(context('other',1).execution.command,null);
  service.bind({id:'other', endsAt:(instant+99)*1000});
  assert.equal(acknowledge(queue[0]),false);
});

test('expired peer cannot accept a late receipt through the mock', () => {
  const {service, peer, queue, acknowledge, step} = mockPair();
  service.submit(peer,samplePlan()); step(86400);
  assert.equal(acknowledge(queue[0]),false);
  assert.equal(service.status().command.state,'failed');
});

test('invalid inputs and uncorrelated positive receipts fail validation', () => {
  const status = {phase:'idle',applied_phase:'idle',observed_at:instant,selection_saved:false};
  assert.equal(cleanAck({state:'acknowledged', error:'storage_unavailable',status,
    command_id:makeID(1),sequence:1}),null);
  assert.equal(cleanCommand({...samplePlan(), extra:1}),null);
  assert.equal(cleanAck({state:'failed',sequence:1,command_id:makeID(1),error:'free text'}),null);
  assert.equal(cleanCommand({...samplePlan(),allowance_seconds:NaN}),null);
  assert.equal(cleanAck({state:'acknowledged', sequence:1,command_id:makeID(1)}),null);
  const {service,peer,queue,acknowledge} = mockPair();
  service.submit(peer,samplePlan());
  assert.equal(acknowledge({...queue[0],sequence:42}),false);
});

test('missing days do not turn into zero-duration nights', () => {
  const sample = summary();
  assert.equal(sample.source,'synthetic');
  assert.equal(sample.rolling_3_day.coverage.missing_days,1);
  assert.equal(sample.rolling_3_day.average_duration_seconds,7.5*3600);
  assert.equal(sample.rolling_7_day.coverage.missing_days,4);
  assert.equal(summarizeSleepHistory([],instant).rolling_3_day.average_duration_seconds,null);
  assert.throws(()=>summarizeSleepHistory([{source:'unknown'}],instant));
});

test('old observations cannot renew freshness and a different session cannot supply status', () => {
  const {service, peer, queue, acknowledge, step} = mockPair();
  service.submit(peer,samplePlan());
  acknowledge(queue[0]);
  const snapshot = service.status().status;
  step(20);
  assert.equal(service.acceptStatus(snapshot, peer), true);
  assert.equal(service.status().status_received_at, instant);
  assert.equal(getSleepContext(service.status(), peer, instant+20).execution.stale,true);
  assert.equal(service.acceptStatus({...snapshot,observed_at:instant+20},'other'), false);
  assert.equal(service.acceptStatus({...snapshot,observed_at:instant+20},peer), true);
  assert.equal(getSleepContext(service.status(),peer,instant+20).execution.stale,false);
});

test('first delivery is immediate at clock zero, and a wrong session cannot fail it', () => {
  const {service, peer, queue} = mockPair();
  service.now = () => 0;
  service.submit(peer,samplePlan());
  assert.equal(queue.length,1);
  const fail = {command_id:makeID(1),sequence:1,state:'failed',error:'invalid_command'};
  assert.equal(service.acceptAck(fail,'different'),false);
  assert.equal(service.status().command.state,'queued');
  assert.equal(service.acceptAck(fail,peer),true);
});
