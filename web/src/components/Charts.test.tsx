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
