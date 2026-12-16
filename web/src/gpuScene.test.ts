import { afterEach, describe, expect, it, vi } from "vitest";

import { CANNOT_BUILD, createScene } from "./gpuScene";

/** A WebGL2 context whose shaders never compile, as on a card or driver
 *  that cannot manage the scene. */
function brokenContext() {
  const loseContext = vi.fn();
  const gl = {
    VERTEX_SHADER: 1,
    FRAGMENT_SHADER: 2,
    COMPILE_STATUS: 3,
    LINK_STATUS: 4,
    createProgram: () => ({}),
    createShader: () => ({}),
    shaderSource: vi.fn(),
    compileShader: vi.fn(),
    getShaderParameter: () => false,
    getShaderInfoLog: () => "ERROR: 0:12: 'gl_VertexID' : undeclared identifier\n",
    attachShader: vi.fn(),
    deleteShader: vi.fn(),
    deleteProgram: vi.fn(),
    getExtension: (name: string) => (name === "WEBGL_lose_context" ? { loseContext } : null),
  };
  return { gl, loseContext };
}

describe("createScene", () => {
  afterEach(() => vi.restoreAllMocks());

  it("says plainly that the card cannot build the scene, and gives the context back", () => {
    const { gl, loseContext } = brokenContext();
    const canvas = document.createElement("canvas");
    vi.spyOn(canvas, "getContext").mockReturnValue(gl as unknown as RenderingContext);
    expect(() => createScene(canvas)).toThrow(CANNOT_BUILD);
    expect(() => createScene(canvas)).toThrow(/Details: ERROR: 0:12: 'gl_VertexID'/);
    expect(loseContext).toHaveBeenCalled();
    expect(gl.deleteShader).toHaveBeenCalled();
    expect(gl.deleteProgram).toHaveBeenCalled();
  });
});
