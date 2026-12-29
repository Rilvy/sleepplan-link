// Free Link timing only. The restriction PoC retains its own 900-second minimum.
export const MIN_PLAN_SECONDS = 60;
export const MIN_ALLOWANCE_SECONDS = 60;
export const MAX_PLAN_SECONDS = 86340;
export const CONFIRMATION_SECONDS = 10;
export const MIN_UPDATE_END_LEAD_SECONDS = CONFIRMATION_SECONDS;
export const validPlanTime = value => Number.isFinite(value) && value >= 0 && value <= 4102444800;
export function validPlanTiming({ start, end, allowance_seconds }) {
  return validPlanTime(start) && validPlanTime(end) && end - start >= MIN_PLAN_SECONDS &&
    end - start <= MAX_PLAN_SECONDS && Number.isFinite(allowance_seconds) &&
    allowance_seconds >= MIN_ALLOWANCE_SECONDS && allowance_seconds <= MAX_PLAN_SECONDS;
}
// Browser/server checks are preliminary; the phone repeats this at actual receipt time.
export function validLinkTiming(command, now, previous = null) {
  if (!validPlanTiming(command) || !validPlanTime(now)) return false;
  if (previous && now >= previous.start) {
    return now < previous.end && command.start === previous.start &&
      command.end - now >= MIN_UPDATE_END_LEAD_SECONDS;
  }
  const actualStart = Math.max(command.start, now + CONFIRMATION_SECONDS);
  return validPlanTime(actualStart) && command.end - actualStart >= MIN_PLAN_SECONDS &&
    command.end - actualStart <= MAX_PLAN_SECONDS;
}
