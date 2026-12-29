import { SleepPlanService } from './sleepplan-service.mjs';
import { summarizeSleepHistory } from './sleep-history-summary.mjs';

// A deterministic loopback recording. The test owns the clock and the response.
export const instant = 2_000_000_000;
export const makeID = n => '00000000-0000-4000-8000-' + String(n).padStart(12, '0');
export const samplePlan = () => ({
  command_id: makeID(1), action: 'commit_sleep_plan',
  start: instant + 60, end: instant + 60 + 8 * 3600, allowance_seconds: 180
});

export function mockPair() {
  let now = instant, online = true;
  const queue = [];
  const service = new SleepPlanService({
    connected: () => online, now: () => now * 1000,
    send: (_, frame) => queue.push(structuredClone(frame))
  });
  const peer = 'fixture';
  service.bind({ id: peer, endsAt: (instant + 86400) * 1000, revoked: false });
  return {
    service, queue, peer,
    setOnline(value) { online = value; },
    step(seconds) { now += seconds; service.tick(); },
    acknowledge(frame) {
      const { command, sequence } = frame;
      if (frame.session_id !== service.session?.id || !service.active() || !online ||
          command.action !== 'commit_sleep_plan') return false;
      const effective = Math.max(command.start, now + 10);
      if (command.end - effective < 60) return service.acceptAck({
        command_id: command.command_id, sequence, state: 'failed', error: 'invalid_command'
      }, frame.session_id);
      return service.acceptAck({
        command_id: command.command_id, sequence, state: 'acknowledged',
        status: {
          phase: 'confirming', applied_phase: 'idle', observed_at: now,
          confirmation_end: now + 10, selection_saved: false,
          plan_id: makeID(2), revision: makeID(3), start: effective,
          end: command.end, allowance_seconds: command.allowance_seconds
        }
      }, frame.session_id);
    }
  };
}

export const exampleNights = [0, 2, 3].map((day, index) => {
  const wake = instant - 3600 - day * 86400;
  return { session_id: makeID(10 + index), revision: makeID(20 + index), source: 'synthetic',
    slept_at: wake - [7, 8, 6][index] * 3600, woke_at: wake, recorded_at: wake + 60, timezone: 'UTC' };
});
export const summary = () => summarizeSleepHistory(exampleNights, instant);
