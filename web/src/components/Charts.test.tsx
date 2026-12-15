import { temperatureLimits } from "./Charts";

const LIMITS = { cpu_temp_warn_c: 90, gpu_temp_warn_c: 85, gpu_hotspot_warn_c: 100 };

describe("temperatureLimits", () => {
  it("draws every part near or over its limit, marking the one that crossed", () => {
    const lines = temperatureLimits(
      {
        cpu_temp_c: [70, 95, null, 88],
        gpu_temp_c: [60, 65, 66, 64],
        gpu_hotspot_c: [80, 90, 89, null],
      },
      LIMITS,
    );
    expect(lines).toHaveLength(2);
    const cpu = lines.find((line) => line.label.startsWith("CPU"));
    const hotSpot = lines.find((line) => line.label.startsWith("GPU hot spot"));
    expect(cpu).toEqual({ value: 90, label: "CPU warning 90 °C", crossed: true });
    expect(hotSpot).toMatchObject({ value: 100, crossed: false });
    expect(hotSpot?.label).toContain("100");
  });

  it("draws nothing for a cool run", () => {
    expect(
      temperatureLimits({ cpu_temp_c: [50, 60], gpu_temp_c: [45, 55], gpu_hotspot_c: [55, 70] }, LIMITS),
    ).toEqual([]);
  });

  it("draws nothing when the limits are missing", () => {
    expect(temperatureLimits({ cpu_temp_c: [95, 99], gpu_temp_c: [90] }, {})).toEqual([]);
  });

  it("skips parts with no readings", () => {
    expect(temperatureLimits({ cpu_temp_c: [null, null], gpu_temp_c: undefined }, LIMITS)).toEqual([]);
  });
});

describe("axis ticks", () => {
  it("keep the decimal that tells two ticks apart", async () => {
    // 109.5 and 110 both read "110" when formatNumber dropped the decimal
    // from 100 up (CPU speed against its rated speed, 2026-12-11).
    const { axisNumber } = await import("./Charts");
    expect([108, 108.5, 109.5, 110, 6000].map(axisNumber)).toEqual(
      [108, 108.5, 109.5, 110, 6000].map((n) => n.toLocaleString(undefined, { maximumFractionDigits: 1 })),
    );
    expect(new Set([109.5, 110].map(axisNumber)).size).toBe(2);
  });
});

describe("frameGaps", () => {
  // Shaped like the smooth golf capture: the series starts 0.031 s into the
  // capture, and a 2,822 ms alt-tab ends 151.987 s after the first frame.
  const frames = {
    t: [0.031, 149.095, 153.0, 178.066, 182.0],
    avg_ms: [7.1, 72.571, 7.0, 91.232, 7.2],
    max_ms: [12.0, 2822.433, 15.0, 3611.406, 14.0],
  };
  const stats = { long_gap_at_s: [151.987, 181.779], long_gap_ms_list: [2822.433, 3611.406] };

  it("takes the gaps out of the line and shades where they were", async () => {
    const { frameGaps } = await import("./Charts");
    const gaps = frameGaps(frames, stats);
    expect(gaps.max_ms).toEqual([12.0, null, 15.0, null, 14.0]);
    expect(gaps.avg_ms).toEqual([7.1, null, 7.0, null, 7.2]);
    expect(gaps.shaded).toHaveLength(2);
    const [from, to] = gaps.shaded[0] ?? [0, 0];
    expect(to).toBeCloseTo(152.018, 3);
    expect(from).toBeCloseTo(152.018 - 2.822433, 3);
  });

  it("leaves the line alone without gaps or with an older result", async () => {
    const { frameGaps } = await import("./Charts");
    for (const none of [null, undefined, {}, { long_gap_at_s: [], long_gap_ms_list: [] }]) {
      const gaps = frameGaps(frames, none);
      expect(gaps.max_ms).toBe(frames.max_ms);
      expect(gaps.shaded).toEqual([]);
    }
  });
});
