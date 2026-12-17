import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { act, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { MemoryRouter } from "react-router-dom";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import { DeviceTestsPage } from "./DeviceTestsPage";

function show({ master = false, path = "/device-tests" } = {}) {
  return render(
    <QueryClientProvider client={new QueryClient({ defaultOptions: { queries: { retry: false } } })}>
      <MemoryRouter initialEntries={[path]}>
        <DeviceTestsPage master={master} />
      </MemoryRouter>
    </QueryClientProvider>,
  );
}

const summary = () => document.querySelector(".dt-text")?.textContent ?? "";

function fakeStream(kind: "audio" | "video") {
  const track = {
    kind,
    label: kind === "audio" ? "Microphone (Test Audio)" : "Test Camera",
    stop: vi.fn(),
    addEventListener: vi.fn(),
    getSettings: () => (kind === "video" ? { width: 1280, height: 720 } : {}),
  };
  return {
    track,
    stream: {
      getTracks: () => [track],
      getAudioTracks: () => (kind === "audio" ? [track] : []),
      getVideoTracks: () => (kind === "video" ? [track] : []),
    },
  };
}

class FakeAudioContext {
  static last: FakeAudioContext | null = null;
  currentTime = 0;
  destination = {};
  closed = false;
  pans: number[] = [];
  oscillators: { stop: ReturnType<typeof vi.fn> }[] = [];
  constructor() {
    FakeAudioContext.last = this;
  }
  private node() {
    const node: Record<string, unknown> = {};
    node.connect = () => node;
    return node;
  }
  private param() {
    return { value: 0, setValueAtTime: vi.fn(), linearRampToValueAtTime: vi.fn(), exponentialRampToValueAtTime: vi.fn(), setTargetAtTime: vi.fn() };
  }
  createOscillator() {
    const osc = { ...this.node(), type: "", frequency: this.param(), start: vi.fn(), stop: vi.fn(), onended: null };
    this.oscillators.push(osc);
    return osc;
  }
  createGain() {
    return { ...this.node(), gain: this.param() };
  }
  createStereoPanner() {
    const pan = this.param();
    const pans = this.pans;
    return {
      ...this.node(),
      pan: new Proxy(pan, {
        set(target, key, value) {
          if (key === "value") pans.push(value as number);
          return Reflect.set(target, key, value);
        },
      }),
    };
  }
  createAnalyser() {
    return { ...this.node(), fftSize: 0, getFloatTimeDomainData: (array: Float32Array) => array.fill(0.0316) };
  }
  createMediaStreamSource() {
    return this.node();
  }
  resume() {
    return Promise.resolve();
  }
  close() {
    this.closed = true;
    return Promise.resolve();
  }
}

describe("DeviceTestsPage", () => {
  beforeEach(() => {
    window.sessionStorage.clear();
  });
  afterEach(() => {
    vi.unstubAllGlobals();
    vi.restoreAllMocks();
  });

  it("shows every section with Pass, Fail and Skip, and the marks in the results", () => {
    show();
    for (const name of ["Screen", "Keyboard", "Mouse and touchpad", "Touch screen", "Speakers", "Microphone", "Camera"]) {
      expect(screen.getByRole("heading", { name })).toBeInTheDocument();
    }
    expect(summary()).toContain("Nothing tested yet");
    const group = screen.getByRole("group", { name: "Result for screen" });
    fireEvent.click(group.querySelector("input[value=pass]") as HTMLInputElement);
    const keyboard = screen.getByRole("group", { name: "Result for keyboard" });
    fireEvent.click(keyboard.querySelector("input[value=fail]") as HTMLInputElement);
    expect(summary()).toContain("- Screen: Pass");
    expect(summary()).toContain("- Keyboard: FAIL");
    expect(summary()).toContain("Failed: Keyboard.");
    // Kept for this tab, so a trip to another page does not lose them.
    expect(window.sessionStorage.getItem("pcdoctor.device-tests")).toContain('"screen":"pass"');
  });

  it("lights each key pressed, counts the rest, and stops on Esc twice", () => {
    show();
    fireEvent.click(screen.getByRole("button", { name: "Start the keyboard test" }));
    expect(screen.getByText(/Listening to the keyboard/)).toBeInTheDocument();
    const tab = new KeyboardEvent("keydown", { code: "Tab", key: "Tab", cancelable: true });
    act(() => {
      window.dispatchEvent(tab);
      window.dispatchEvent(new KeyboardEvent("keyup", { code: "Tab", key: "Tab" }));
    });
    expect(tab.defaultPrevented).toBe(true); // the page does not move the focus
    fireEvent.keyDown(window, { code: "KeyJ", key: "j" });
    expect(document.querySelector('[data-code="KeyJ"]')).toHaveClass("down");
    fireEvent.keyUp(window, { code: "KeyJ", key: "j" });
    expect(document.querySelector('[data-code="KeyJ"]')).toHaveClass("seen");
    expect(screen.getByText("2 of 77 keys (2 presses)")).toBeInTheDocument();
    expect(summary()).toContain("2 of 77 keys pressed");
    fireEvent.keyDown(window, { code: "Escape", key: "Escape" });
    fireEvent.keyUp(window, { code: "Escape", key: "Escape" });
    fireEvent.keyDown(window, { code: "Escape", key: "Escape" });
    expect(screen.getByRole("button", { name: "Start the keyboard test" })).toBeInTheDocument();
    expect(summary()).not.toContain("double presses"); // the stopping Esc is not counted
    // Once stopped, keys go to the page again.
    fireEvent.keyDown(window, { code: "KeyZ", key: "z" });
    expect(document.querySelector('[data-code="KeyZ"]')).not.toHaveClass("seen");
  });

  it("shows a key held down as stuck", () => {
    vi.useFakeTimers();
    try {
      let now = 1000;
      vi.spyOn(performance, "now").mockImplementation(() => now);
      show();
      fireEvent.click(screen.getByRole("button", { name: "Start the keyboard test" }));
      fireEvent.keyDown(window, { code: "KeyS", key: "s" });
      now = 4000;
      act(() => {
        vi.advanceTimersByTime(600);
      });
      expect(document.querySelector('[data-code="KeyS"]')).toHaveClass("stuck");
      expect(screen.getByText("Held down now")).toBeInTheDocument();
    } finally {
      vi.useRealTimers();
    }
  });

  it("goes through the screen colours and gives the focus back on Esc", () => {
    show();
    const start = screen.getByRole("button", { name: "Start the screen test" });
    fireEvent.click(start);
    const dialog = screen.getByRole("dialog");
    expect(dialog).toHaveAccessibleName("Screen test, Black, step 1 of 8");
    fireEvent.click(dialog);
    expect(dialog).toHaveAccessibleName("Screen test, White, step 2 of 8");
    fireEvent.keyDown(dialog, { key: "ArrowLeft" });
    expect(dialog).toHaveAccessibleName("Screen test, Black, step 1 of 8");
    fireEvent.keyDown(dialog, { key: "Escape" });
    expect(screen.queryByRole("dialog")).toBeNull();
  });

  it("keeps the moving block still when the PC asks for reduced motion", () => {
    vi.stubGlobal("matchMedia", (query: string) => ({ matches: query.includes("reduce"), media: query }));
    show();
    fireEvent.click(screen.getByRole("button", { name: "Start the screen test" }));
    const dialog = screen.getByRole("dialog");
    for (let i = 0; i < 7; i++) fireEvent.keyDown(dialog, { key: "ArrowRight" });
    expect(dialog).toHaveAccessibleName(/Moving block/);
    expect(screen.getByText(/press P to move it/)).toBeInTheDocument();
    fireEvent.keyDown(dialog, { key: "ArrowRight" });
    expect(screen.queryByRole("dialog")).toBeNull();
  });

  it("counts mouse buttons and the wheel without scrolling the page", () => {
    show();
    const pad = screen.getByText(/Click, scroll and press the side buttons here/).parentElement as HTMLElement;
    fireEvent.mouseDown(pad, { button: 0 });
    fireEvent.mouseUp(pad, { button: 0 });
    fireEvent.mouseDown(pad, { button: 2 });
    fireEvent.mouseUp(pad, { button: 2 });
    const scroll = new WheelEvent("wheel", { deltaY: -100, cancelable: true, bubbles: true });
    act(() => {
      pad.dispatchEvent(scroll);
    });
    expect(scroll.defaultPrevented).toBe(true);
    expect(summary()).toContain("buttons that worked: left, right; wheel up 1, down 0");
  });

  it("says when the PC has no touch screen", () => {
    show();
    expect(screen.getByText(/does not report a touch screen/)).toBeInTheDocument();
  });

  it("plays the left speaker only, at a low volume, and closes the sound on leaving", () => {
    vi.stubGlobal("AudioContext", FakeAudioContext);
    const view = show();
    expect(screen.getByRole("slider", { name: /Volume: 20%/ })).toHaveValue("20");
    fireEvent.click(screen.getByRole("button", { name: "Left only" }));
    const context = FakeAudioContext.last as FakeAudioContext;
    expect(context.pans).toEqual([-1]);
    expect(screen.getByRole("button", { name: "Left only" })).toHaveAttribute("aria-pressed", "true");
    expect(screen.getByText("Playing: left only.")).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Stop" }));
    expect(context.oscillators[0]?.stop).toHaveBeenCalled();
    view.unmount();
    expect(context.closed).toBe(true);
  });

  it("explains that the microphone and camera need a secure address", () => {
    vi.stubGlobal("isSecureContext", false);
    show();
    expect(screen.getAllByText(/only on a secure address/)).toHaveLength(2);
    expect(screen.queryByRole("button", { name: "Start the camera" })).toBeNull();
  });

  it("asks for the camera only on a click and stops it on leaving", async () => {
    vi.stubGlobal("isSecureContext", true);
    const { stream, track } = fakeStream("video");
    const getUserMedia = vi.fn(async () => stream);
    vi.stubGlobal("navigator", { ...navigator, mediaDevices: { getUserMedia } });
    vi.spyOn(HTMLMediaElement.prototype, "play").mockImplementation(() => Promise.resolve());
    const view = show();
    expect(getUserMedia).not.toHaveBeenCalled();
    fireEvent.click(screen.getByRole("button", { name: "Start the camera" }));
    expect(await screen.findByText("Picture 1280 x 720")).toBeInTheDocument();
    expect(getUserMedia).toHaveBeenCalledWith({ video: true, audio: false });
    expect(summary()).toContain("picture 1280 x 720");
    view.unmount();
    expect(track.stop).toHaveBeenCalled();
  });

  it("explains a refused camera in plain words", async () => {
    vi.stubGlobal("isSecureContext", true);
    const getUserMedia = vi.fn(async () => {
      throw Object.assign(new Error("denied"), { name: "NotAllowedError" });
    });
    vi.stubGlobal("navigator", { ...navigator, mediaDevices: { getUserMedia } });
    show();
    fireEvent.click(screen.getByRole("button", { name: "Start the camera" }));
    expect(await screen.findByText(/The camera was not allowed/)).toBeInTheDocument();
  });

  it("shows the microphone level and keeps the loudest, never the device name in the results", async () => {
    vi.stubGlobal("isSecureContext", true);
    vi.stubGlobal("AudioContext", FakeAudioContext);
    vi.stubGlobal("requestAnimationFrame", (callback: FrameRequestCallback) => setTimeout(() => callback(1000), 0) as unknown as number);
    vi.stubGlobal("cancelAnimationFrame", (id: number) => clearTimeout(id));
    const { stream, track } = fakeStream("audio");
    vi.stubGlobal("navigator", { ...navigator, mediaDevices: { getUserMedia: vi.fn(async () => stream) } });
    show();
    fireEvent.click(screen.getByRole("button", { name: "Start the microphone" }));
    const meter = await screen.findByRole("meter", { name: "Microphone level" });
    await waitFor(() => expect(meter).toHaveAttribute("aria-valuenow", "50"));
    expect(screen.getByText(/Microphone \(Test Audio\)/)).toBeInTheDocument();
    expect(summary()).toContain("loudest level 50 of 100");
    expect(summary()).not.toContain("Test Audio");
    fireEvent.click(screen.getByRole("button", { name: "Stop the microphone" }));
    expect(track.stop).toHaveBeenCalled();
  });

  it("copies the results as text", async () => {
    const writeText = vi.fn(async () => undefined);
    vi.stubGlobal("navigator", { ...navigator, clipboard: { writeText } });
    show();
    fireEvent.click(screen.getByRole("button", { name: "Copy results as text" }));
    expect(await screen.findByText("Copied the results as text.")).toBeInTheDocument();
    expect(writeText).toHaveBeenCalledWith(expect.stringContaining("Device tests"));
  });

  it("shows the text to copy by hand when the browser will not copy", async () => {
    vi.stubGlobal("navigator", { ...navigator, clipboard: undefined });
    show();
    fireEvent.click(screen.getByRole("button", { name: "Copy results as text" }));
    expect(await screen.findByRole("textbox", { name: "Results as text" })).toBeInTheDocument();
  });

  it("adds the results to a run's notes for the technician", async () => {
    const calls: { url: string; method: string; body: unknown }[] = [];
    vi.stubGlobal(
      "fetch",
      vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
        const url = String(input);
        const method = init?.method ?? "GET";
        calls.push({ url, method, body: init?.body ? JSON.parse(String(init.body)) : null });
        return new Response(JSON.stringify({ id: "abc", label: "Dell laptop", notes: "Fan noisy." }), {
          status: 200,
          headers: { "Content-Type": "application/json" },
        });
      }),
    );
    show({ master: true, path: "/device-tests?run=abc" });
    const add = await screen.findByRole("button", { name: "Add to the run's notes" });
    await waitFor(() => expect(add).toBeEnabled());
    expect(screen.getByRole("link", { name: "Back to the run: Dell laptop" })).toHaveAttribute("href", "/runs/abc");
    fireEvent.click(add);
    expect(await screen.findByText("Added to the run's notes.")).toBeInTheDocument();
    const patch = calls.find((call) => call.method === "PATCH");
    expect(patch?.url).toContain("/api/runs/abc");
    expect((patch?.body as { notes: string }).notes).toMatch(/^Fan noisy\.\n\nDevice tests/);
  });

  it("forgets a key still held when the test is stopped, rather than show it stuck", () => {
    show();
    fireEvent.click(screen.getByRole("button", { name: "Start the keyboard test" }));
    fireEvent.keyDown(window, { code: "KeyA", key: "a" });
    fireEvent.click(screen.getByRole("button", { name: "Stop the keyboard test" }));
    fireEvent.keyUp(window, { code: "KeyA", key: "a" }); // not heard: the test stopped
    expect(document.querySelector('[data-code="KeyA"]')).not.toHaveClass("down");
    expect(document.querySelector('[data-code="KeyA"]')).toHaveClass("seen");
  });

  it("keeps Tab in the screen test, and its keys work while the keyboard test listens", () => {
    show();
    fireEvent.click(screen.getByRole("button", { name: "Start the keyboard test" }));
    fireEvent.click(screen.getByRole("button", { name: "Start the screen test" }));
    const dialog = screen.getByRole("dialog");
    expect(fireEvent.keyDown(dialog, { key: "Tab", code: "Tab" })).toBe(false); // focus stays on the colour
    fireEvent.keyDown(dialog, { key: "ArrowRight", code: "ArrowRight" });
    expect(dialog).toHaveAccessibleName("Screen test, White, step 2 of 8");
    expect(document.querySelector('[data-code="ArrowRight"]')).not.toHaveClass("seen");
    fireEvent.keyDown(dialog, { key: "Escape", code: "Escape" });
    expect(screen.queryByRole("dialog")).toBeNull();
  });

  it("stops a camera granted after the page was left, and asks only once for two clicks", async () => {
    vi.stubGlobal("isSecureContext", true);
    const { stream, track } = fakeStream("video");
    let grant: (value: unknown) => void = () => undefined;
    const getUserMedia = vi.fn(() => new Promise((resolve) => (grant = resolve)));
    vi.stubGlobal("navigator", { ...navigator, mediaDevices: { getUserMedia } });
    const view = show();
    const start = screen.getByRole("button", { name: "Start the camera" });
    fireEvent.click(start);
    fireEvent.click(start);
    expect(getUserMedia).toHaveBeenCalledTimes(1);
    view.unmount();
    await act(async () => {
      grant(stream);
      await Promise.resolve();
    });
    expect(track.stop).toHaveBeenCalled();
  });

  it("stops a microphone granted after the page was left", async () => {
    vi.stubGlobal("isSecureContext", true);
    vi.stubGlobal("AudioContext", FakeAudioContext);
    const { stream, track } = fakeStream("audio");
    let grant: (value: unknown) => void = () => undefined;
    const getUserMedia = vi.fn(() => new Promise((resolve) => (grant = resolve)));
    vi.stubGlobal("navigator", { ...navigator, mediaDevices: { getUserMedia } });
    const view = show();
    const start = screen.getByRole("button", { name: "Start the microphone" });
    fireEvent.click(start);
    fireEvent.click(start);
    expect(getUserMedia).toHaveBeenCalledTimes(1);
    view.unmount();
    await act(async () => {
      grant(stream);
      await Promise.resolve();
    });
    expect(track.stop).toHaveBeenCalled();
  });

  it("measures the microphone afresh after Start again", async () => {
    vi.stubGlobal("isSecureContext", true);
    vi.stubGlobal("AudioContext", FakeAudioContext);
    vi.stubGlobal("requestAnimationFrame", (callback: FrameRequestCallback) => setTimeout(() => callback(1000), 0) as unknown as number);
    vi.stubGlobal("cancelAnimationFrame", (id: number) => clearTimeout(id));
    vi.stubGlobal("navigator", { ...navigator, mediaDevices: { getUserMedia: vi.fn(async () => fakeStream("audio").stream) } });
    show();
    fireEvent.click(screen.getByRole("button", { name: "Start the microphone" }));
    await waitFor(() => expect(summary()).toContain("loudest level 50 of 100"));
    fireEvent.click(screen.getByRole("button", { name: "Stop the microphone" }));
    fireEvent.click(screen.getByRole("button", { name: "Start again" }));
    expect(summary()).not.toContain("loudest level");
    fireEvent.click(screen.getByRole("button", { name: "Start the microphone" }));
    await waitFor(() => expect(summary()).toContain("loudest level 50 of 100"));
    fireEvent.click(screen.getByRole("button", { name: "Stop the microphone" }));
  });

  it("does not cut the results off when the run's notes are nearly full", async () => {
    const methods: string[] = [];
    vi.stubGlobal(
      "fetch",
      vi.fn(async (_input: RequestInfo | URL, init?: RequestInit) => {
        methods.push(init?.method ?? "GET");
        return new Response(JSON.stringify({ id: "abc", label: "", notes: "x".repeat(19990) }), {
          status: 200,
          headers: { "Content-Type": "application/json" },
        });
      }),
    );
    show({ master: true, path: "/device-tests?run=abc" });
    const add = await screen.findByRole("button", { name: "Add to the run's notes" });
    await waitFor(() => expect(add).toBeEnabled());
    fireEvent.click(add);
    expect(await screen.findByText(/notes are too long to add the results/)).toBeInTheDocument();
    expect(screen.queryByText("Added to the run's notes.")).toBeNull();
    expect(methods).not.toContain("PATCH");
  });

  it("offers no notes button to a guest", () => {
    show({ path: "/device-tests?run=abc" });
    expect(screen.queryByRole("button", { name: "Add to the run's notes" })).toBeNull();
  });
});
