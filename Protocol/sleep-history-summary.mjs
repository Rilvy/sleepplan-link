// A source-neutral factual read model: this phase admits synthetic only.
// A device adapter would have to identify its source and never relabel an
// inference as user confirmation. No medical or permission decision is computed.
export const HISTORY_MISSING_CODES = ['history_unavailable', 'no_confirmed_sessions',
  'rolling_3_day_incomplete', 'rolling_7_day_incomplete'];

export function projectSleepSession(record) {
  return { session_id: record.session_id, revision: record.revision,
    slept_at: record.slept_at, woke_at: record.woke_at, timezone: record.timezone,
    source: record.source, recorded_at: record.recorded_at,
    duration_seconds: record.woke_at - record.slept_at };
}

function rollingWindow(records, days, asOf) {
  const start = asOf - days * 86400;
  // Sessions are assigned by wake time, not split across days/timezones. Coverage
  // is occupied rolling 24h buckets, not evidence of continuous sleep tracking.
  const included = records.filter(record => record.woke_at > start && record.woke_at <= asOf);
  const covered = new Set(included.map(record => Math.floor((asOf - record.woke_at) / 86400))).size;
  const total = included.reduce((sum, record) => sum + record.woke_at - record.slept_at, 0);
  return { window_start: start, window_end: asOf, recorded_sessions: included.length,
    total_duration_seconds: total, average_duration_seconds: included.length ? total / included.length : null,
    coverage: { covered_days: covered, window_days: days, missing_days: days - covered,
      basis: 'rolling_24h_buckets_by_wake_time' } };
}

export function summarizeSleepHistory(records, asOf) {
  if (records.some(r => r.source !== "synthetic" || !Number.isFinite(r.slept_at) || !Number.isFinite(r.woke_at) || r.woke_at <= r.slept_at || r.woke_at > asOf)) throw new TypeError("Invalid synthetic fixture");
  const recent = [...records].sort((a, b) => b.woke_at - a.woke_at || b.recorded_at - a.recorded_at);
  const three = rollingWindow(records, 3, asOf), seven = rollingWindow(records, 7, asOf);
  const missing = [];
  if (!records.length) missing.push('no_confirmed_sessions');
  if (three.coverage.missing_days) missing.push('rolling_3_day_incomplete');
  if (seven.coverage.missing_days) missing.push('rolling_7_day_incomplete');
  return { ok: true, error: null, as_of: asOf, source: 'synthetic', quality: 'fixture',
    // This means coverage of all three recent buckets, never health adequacy or
    // permission to use an app. Missing a bucket is missing data, not zero sleep.
    data_sufficient: three.coverage.missing_days === 0, missing_codes: missing,
    last_session: recent.length ? projectSleepSession(recent[0]) : null,
    rolling_3_day: three, rolling_7_day: seven,
    recent_sessions: recent.slice(0, 7).map(projectSleepSession) };
}

export function unavailableSleepSummary(asOf, error) {
  return { ok: false, error, as_of: asOf, source: 'synthetic', quality: 'fixture',
    data_sufficient: false, missing_codes: ['history_unavailable'], last_session: null,
    rolling_3_day: null, rolling_7_day: null, recent_sessions: [] };
}

export function narrowSleepSummary(summary) {
  const { recent_sessions, ...narrow } = summary;
  return narrow;
}
