// One set of envelopes and clocks for all three visualizations.
function makeIntervalWave() {
  const env = [0, 0, 0],
    bed = [0, 0, 0];
  let last = -1,
    angle = -1.28,
    breath = 0,
    speed = 0;
  const bell = (distance, k) => Math.exp(-k * distance * distance);
  function follow(i, rms, dt) {
    const db = 20 * Math.log10(Math.max(1e-6, rms));
    const level = Math.max(0, Math.min(1, (db + 60 + 3 * i) / 52));
    // Emphasize a new kick even when the master is already loud.
    const hit = Math.max(0, level - bed[i]);
    bed[i] += (level - bed[i]) * (1 - Math.exp(-dt / 0.29));
    const target = Math.min(1, level * 0.33 + 3.6 * hit);
    env[i] +=
      (target - env[i]) *
      (1 - Math.exp(-dt / (target > env[i] ? 0.022 : 0.155)));
    return env[i];
  }
  return function frame(time, low, mid, high, count, style = "record") {
    const dt = last < 0 ? 1 / 30 : Math.max(0, Math.min(0.1, time - last));
    last = time;
    const b = follow(0, low, dt),
      m = follow(1, mid, dt),
      h = follow(2, high, dt);
    const energy = Math.max(b, m, h);
    // Integrate speed so a beat changes the weight of the dot without skipping an arc.
    speed += (energy - speed) * (1 - Math.exp(-dt / 0.35));
    angle += dt * (0.24 + 0.64 * speed);
    breath += dt * 0.82;
    const a = Math.sin(breath);
    const { sin, cos, PI } = Math;
    // Geometry in a 455 x 148 design space with the origin at its center.
    if (style === "rings") {
      const phase = 0.5 * breath;
      const out = [energy, 45 + 50 * a, -16, 15 + 3 * b];
      for (let i = 0; i < 24; i++) {
        const u = i / 23;
        const dx = (u - 0.5) * (284 + 26 * b);
        const tilt = 0.49 + 0.34 * a + 0.73 * sin(u * 4 + phase) + 0.1 * h;
        const rx = 44 + 22 * cos(5 * u + phase);
        const ry = Math.min(
          70,
          48 + 13 * cos((u - 0.5) * 4.92) + 9 * b + 6 * m * sin(u * 5),
        );
        out.push(dx, rx, ry, tilt, Math.min(1, 0.9 - 0.38 * cos(u * 6)));
      }
      return out;
    }
    if (style === "track") {
      const out = [energy, 62, 7 + 2 * b];
      for (let i = 0; i < 96; i++) {
        const f = i / 95;
        const rest =
          5 +
          17 * cos(18 * f) ** 2 +
          26 * bell(f - 0.33, 470) +
          14 * bell(f - 0.65, 450) +
          5 * sin(34 * f + a) +
          4 * cos(i * 2.6) +
          4 * sin(i * 0.91);
        const level = 19 * b + 9 * m * sin(i * 0.23) + 9 * h * cos(i * 0.93);
        const length = 1.5 + sin(PI * f) ** 0.9 * Math.max(0, rest + level);
        out.push(Math.min(66, length * (1 + 0.061 * a)));
      }
      return out;
    }
    const out = [energy, angle, 0.185 + 0.037 * b];
    const idle = 1 + 0.085 * a;
    for (const side of [-1, 1]) {
      for (let i = 0; i < count; ++i) {
        const u = i / (count - 1);
        const f = u + (side < 0 ? 0.085 : 0);
        // Fixed accents break up the outline without moving peaks between bars.
        const grain = 3 * Math.sin(i * 2.55) + 1.4 * Math.cos(i * 3.3);
        const rest =
          4 +
          grain +
          16 * bell(f - 0.17, 48) +
          17 * bell(f - 0.56, 72) +
          3 * Math.cos(f * 15 + 1);
        const level =
          28 * b * bell(f - 0.09, 21) +
          23 * m * bell(f - 0.48, 44) +
          31 * h * bell(f - 0.79, 52);
        const length =
          1.25 +
          (1 - u) ** 0.62 *
            (Math.max(0, rest) * idle + level * (1 + grain * 0.045));
        out.push(Math.min(1, length / 54));
      }
    }
    return out;
  };
}
if (typeof module !== "undefined") module.exports = { makeIntervalWave };
