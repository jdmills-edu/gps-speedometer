// Acceleration from GPS speed: a live g-meter and a 0–60 timer.
// Same rules as ios/Speedo/Acceleration.swift: keep the two in step.
//
// Both work on Doppler speed (coords.speed), which is far steadier than speed worked out
// from positions; times are the fixes' own timestamps, in seconds.
(function (root) {
'use strict';

const G = 9.80665;
const WINDOW = 2.5;   // s of speed history in the slope fit (about 3 fixes at 1 Hz)
const MIN_SPAN = 0.5; // s the history must cover before there is a slope
const MAX_GAP = 3;    // s between fixes before history is dropped / a run aborted
const MAX_G = 1.5;    // beyond this it's a GPS glitch, not a car
const STOPPED = 0.3;  // m/s, same as the speed squelch
const DROP = 1.5;     // m/s below a run's peak speed that aborts it
const MAX_RUN = 30;   // s

const TARGETS = {
  mph: {key: '60mph', mps: 26.8224, label: '0–60 mph', short: '0–60'},
  metric: {key: '100kmh', mps: 100 / 3.6, label: '0–100 km/h', short: '0–100'},
};
const targetFor = unit => unit === 'mph' ? TARGETS.mph : TARGETS.metric;

/** Longitudinal acceleration in g: least-squares slope of speed over the last WINDOW seconds. */
class GMeter {
  constructor() { this.samples = []; this.g = null; this.up = 0; this.down = 0; }

  add(t, v) {
    const s = this.samples, last = s[s.length - 1];
    if (last && t <= last.t) return;
    if (last && t - last.t > MAX_GAP) s.length = 0;
    else if (last && Math.abs(v - last.v) / (t - last.t) > MAX_G * G) return; // a jump no car makes
    s.push({t, v});
    while (t - s[0].t > WINDOW) s.shift();
    this.g = null;
    if (s.length < 2 || t - s[0].t < MIN_SPAN) return;
    const n = s.length;
    let mt = 0, mv = 0;
    for (const p of s) { mt += p.t / n; mv += p.v / n; }
    let sxx = 0, sxy = 0;
    for (const p of s) { sxx += (p.t - mt) * (p.t - mt); sxy += (p.t - mt) * (p.v - mv); }
    const g = sxy / sxx / G;
    if (Math.abs(g) > MAX_G) return;
    this.g = g;
    if (n >= 3) { this.up = Math.max(this.up, g); this.down = Math.min(this.down, g); }
  }

  drop() { this.samples = []; this.g = null; }
  resetPeaks() { this.up = 0; this.down = 0; }
}

/**
 * 0–60 mph (or 0–100 km/h) timer. Arms when stopped, times from the estimated moment of
 * launch to the interpolated moment the target speed is crossed.
 * States: waiting, armed, running, done, aborted.
 */
class LaunchTimer {
  constructor() {
    this.state = 'waiting'; this.note = ''; this.newBest = false;
    this.results = {}; // target key -> {last, best}
    this.target = TARGETS.mph; this.launch = 0;
    this.t0 = 0; this.prev = null; this.first = null; this.launchFixed = false; this.peak = 0;
  }

  setTarget(tg) {
    if (tg.key === this.target.key) return;
    if (this.state === 'running') this.abort('Units changed');
    this.target = tg;
  }

  /** v: speed in m/s (null if unknown); doppler: v is GPS speed; good: accuracy < 50 m. */
  update(t, v, doppler, good) {
    const prev = this.prev;
    if (prev && t <= prev.t) return;
    if (v == null || !good) return this.lost('Weak GPS');
    if (prev && t - prev.t > MAX_GAP) { if (this.state === 'running') this.abort('GPS gap'); }
    else if (prev && Math.abs(v - prev.v) / (t - prev.t) > MAX_G * G) return; // a jump no car makes

    if (v < STOPPED) { // stopped: any speed source will do, so a stop always arms
      this.state = 'armed'; this.note = ''; this.newBest = false;
      this.t0 = t; this.prev = {t, v};
      return;
    }
    if (!doppler) return this.lost('No GPS speed');

    if (this.state === 'armed') {
      this.state = 'running'; this.launch = this.t0;
      this.first = {t, v}; this.launchFixed = false; this.peak = v;
    } else if (this.state === 'running') {
      if (!this.launchFixed) {
        // Project the first two moving fixes back to zero speed to place the launch.
        const a = (v - this.first.v) / (t - this.first.t);
        if (a > 0) this.launch = Math.min(this.first.t, Math.max(this.t0, this.first.t - this.first.v / a));
        this.launchFixed = true;
      }
      if (v < this.peak - DROP) this.abort('Slowed down');
      else if (t - this.launch > MAX_RUN) this.abort('Took over 30 s');
      else this.peak = Math.max(this.peak, v);
    }

    if (this.state === 'running' && prev && v >= this.target.mps) {
      const finish = prev.t + (this.target.mps - prev.v) / (v - prev.v) * (t - prev.t);
      const time = finish - this.launch;
      const r = this.results[this.target.key] || (this.results[this.target.key] = {last: null, best: null});
      r.last = time;
      this.newBest = r.best == null || time < r.best;
      if (this.newBest) r.best = time;
      this.state = 'done';
    }
    this.prev = {t, v};
  }

  lost(why) {
    if (this.state === 'running') this.abort(why);
    else if (this.state === 'armed') this.state = 'waiting';
    this.prev = null;
  }

  abort(why) { this.state = 'aborted'; this.note = why; }
  stop() { this.state = 'waiting'; this.note = ''; this.prev = null; }
  clearResults() {
    this.results = {}; this.newBest = false;
    if (this.state === 'done' || this.state === 'aborted') { this.state = 'waiting'; this.note = ''; }
  }
  result() { return this.results[this.target.key] || {last: null, best: null}; }
}

const fmtG = g => g == null ? '--' : (g >= 0.005 ? '+' : g <= -0.005 ? '−' : '') + Math.abs(g).toFixed(2) + ' g';
const fmtTime = s => s == null ? '--' : s.toFixed(1) + ' s';

const api = {G, TARGETS, targetFor, GMeter, LaunchTimer, fmtG, fmtTime};
if (typeof module !== 'undefined' && module.exports) module.exports = api;
else root.Accel = api;
})(this);
