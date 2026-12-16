// The graphics load test's scene, drawn with WebGL2: a slowly turning
// spiral of faceted crystals, each lit by six moving lights with a
// noise-bumped surface, over a raymarched field of stone pillars with soft
// shadows and fog. It is our own scene, made only to load the graphics
// card in a steady, repeatable way. Each frame draws the whole scene
// `draws` times into an off-screen image of a fixed size, then shows it.
import { RENDER_HEIGHT, RENDER_WIDTH } from "./gpuTest";

const CRYSTALS = 3000;

const BACKGROUND_VS = `#version 300 es
out vec2 vUv;
void main() {
  vec2 p = vec2(float((gl_VertexID << 1) & 2), float(gl_VertexID & 2));
  vUv = p;
  gl_Position = vec4(p * 2.0 - 1.0, 0.0, 1.0);
}`;

const BACKGROUND_FS = `#version 300 es
precision highp float;
in vec2 vUv;
out vec4 outColor;
uniform vec3 uEye;
uniform vec3 uRight;
uniform vec3 uUp;
uniform vec3 uForward;
uniform float uTan;
uniform float uAspect;
uniform float uTime;

float hash2(vec2 p) {
  p = fract(p * vec2(123.34, 456.21));
  p += dot(p, p + 45.32);
  return fract(p.x * p.y);
}

float roundBox(vec3 p, vec3 b, float r) {
  vec3 q = abs(p) - b + r;
  return length(max(q, 0.0)) + min(max(q.x, max(q.y, q.z)), 0.0) - r;
}

float field(vec3 p) {
  float ground = p.y + 4.0;
  vec2 cell = floor(p.xz / 2.4);
  vec2 local = mod(p.xz, 2.4) - 1.2;
  float h = 0.4 + 2.2 * hash2(cell) + 0.25 * sin(uTime * 0.4 + hash2(cell + 7.0) * 6.28);
  float pillar = roundBox(vec3(local.x, p.y + 4.0 - h, local.y), vec3(0.62, h, 0.62), 0.12);
  return min(ground, pillar);
}

vec3 normalAt(vec3 p) {
  const vec2 k = vec2(1.0, -1.0);
  const float e = 0.002;
  return normalize(k.xyy * field(p + k.xyy * e) + k.yyx * field(p + k.yyx * e) +
                   k.yxy * field(p + k.yxy * e) + k.xxx * field(p + k.xxx * e));
}

float softShadow(vec3 ro, vec3 rd) {
  float res = 1.0;
  float t = 0.05;
  for (int i = 0; i < 28; i++) {
    float h = field(ro + rd * t);
    res = min(res, 10.0 * h / t);
    t += clamp(h, 0.04, 0.6);
    if (res < 0.01 || t > 18.0) break;
  }
  return clamp(res, 0.0, 1.0);
}

float occlusion(vec3 p, vec3 n) {
  float o = 0.0;
  float w = 1.0;
  for (int i = 1; i <= 5; i++) {
    float d = 0.12 * float(i);
    o += w * (d - field(p + n * d));
    w *= 0.6;
  }
  return clamp(1.0 - 2.0 * o, 0.0, 1.0);
}

void main() {
  vec2 uv = vUv * 2.0 - 1.0;
  vec3 rd = normalize(uForward + uv.x * uTan * uAspect * uRight + uv.y * uTan * uUp);
  vec3 sky = mix(vec3(0.045, 0.038, 0.034), vec3(0.11, 0.075, 0.055), clamp(rd.y * 0.5 + 0.5, 0.0, 1.0));
  float t = 0.0;
  bool hit = false;
  for (int i = 0; i < 96; i++) {
    float d = field(uEye + rd * t);
    if (d < 0.001 * t) { hit = true; break; }
    t += d * 0.8;
    if (t > 70.0) break;
  }
  vec3 color = sky;
  if (hit) {
    vec3 p = uEye + rd * t;
    vec3 n = normalAt(p);
    vec3 sun = normalize(vec3(0.5, 0.7, -0.35));
    float diffuse = max(dot(n, sun), 0.0) * softShadow(p + n * 0.01, sun);
    float ao = occlusion(p, n);
    vec3 stone = mix(vec3(0.16, 0.14, 0.12), vec3(0.24, 0.2, 0.17), hash2(floor(p.xz / 2.4)));
    color = stone * (0.18 * ao + 1.1 * diffuse * vec3(1.0, 0.86, 0.72));
    color += 0.04 * ao * vec3(0.9, 0.45, 0.2) * max(n.y, 0.0);
    color = mix(color, sky, 1.0 - exp(-0.0009 * t * t));
  }
  outColor = vec4(pow(color, vec3(0.4545)), 1.0);
}`;

const CRYSTAL_VS = `#version 300 es
layout(location = 0) in vec3 aPos;
layout(location = 1) in vec3 aNormal;
uniform mat4 uViewProj;
uniform float uTime;
uniform float uCount;
out vec3 vNormal;
out vec3 vWorld;
out float vSeed;

float hash(float n) { return fract(sin(n) * 43758.5453123); }

mat3 turn(float a, float b) {
  float ca = cos(a), sa = sin(a), cb = cos(b), sb = sin(b);
  mat3 y = mat3(ca, 0.0, -sa, 0.0, 1.0, 0.0, sa, 0.0, ca);
  mat3 x = mat3(1.0, 0.0, 0.0, 0.0, cb, sb, 0.0, -sb, cb);
  return y * x;
}

void main() {
  float id = float(gl_InstanceID);
  float seed = hash(id * 1.37 + 0.5);
  float share = sqrt(id / uCount);
  float radius = 2.2 + 10.5 * share;
  float angle = id * 2.39996 + uTime * (0.09 - 0.05 * share);
  vec3 center = vec3(cos(angle) * radius, 0.4 * sin(angle * 3.0 + id) + (seed - 0.5) * 2.2, sin(angle) * radius);
  float size = 0.06 + 0.12 * hash(id * 7.1);
  mat3 spin = turn(uTime * (0.3 + seed), seed * 6.28 + uTime * 0.2);
  vec3 local = aPos * vec3(size, size * 1.7, size);
  vWorld = center + spin * local;
  vNormal = normalize(spin * (aNormal / vec3(1.0, 1.7, 1.0)));
  vSeed = seed;
  gl_Position = uViewProj * vec4(vWorld, 1.0);
}`;

const CRYSTAL_FS = `#version 300 es
precision highp float;
in vec3 vNormal;
in vec3 vWorld;
in float vSeed;
out vec4 outColor;
uniform vec3 uEye;
uniform float uTime;

float hash3(vec3 p) {
  p = fract(p * 0.3183099 + 0.1);
  p *= 17.0;
  return fract(p.x * p.y * p.z * (p.x + p.y + p.z));
}

float noise(vec3 x) {
  vec3 i = floor(x);
  vec3 f = fract(x);
  f = f * f * (3.0 - 2.0 * f);
  return mix(mix(mix(hash3(i), hash3(i + vec3(1, 0, 0)), f.x),
                 mix(hash3(i + vec3(0, 1, 0)), hash3(i + vec3(1, 1, 0)), f.x), f.y),
             mix(mix(hash3(i + vec3(0, 0, 1)), hash3(i + vec3(1, 0, 1)), f.x),
                 mix(hash3(i + vec3(0, 1, 1)), hash3(i + vec3(1, 1, 1)), f.x), f.y), f.z);
}

float fbm(vec3 p) {
  float v = 0.0;
  float a = 0.5;
  for (int i = 0; i < 5; i++) {
    v += a * noise(p);
    p = p * 2.03 + vec3(1.7, 9.2, 3.1);
    a *= 0.5;
  }
  return v;
}

void main() {
  vec3 p = vWorld * 5.0;
  float e = 0.05;
  float base = fbm(p);
  vec3 bump = vec3(fbm(p + vec3(e, 0, 0)) - base, fbm(p + vec3(0, e, 0)) - base, fbm(p + vec3(0, 0, e)) - base) / e;
  vec3 n = normalize(normalize(vNormal) - 0.12 * bump);
  vec3 v = normalize(uEye - vWorld);
  vec3 tint = mix(vec3(0.91, 0.87, 0.81), vec3(0.94, 0.42, 0.14), step(0.82, vSeed));
  vec3 color = tint * 0.05;
  for (int i = 0; i < 6; i++) {
    float fi = float(i);
    float a = uTime * (0.25 + 0.04 * fi) + fi * 1.0472;
    vec3 lp = vec3(cos(a) * (6.0 + fi), 1.5 + sin(uTime * 0.7 + fi) * 1.5, sin(a) * (6.0 + fi));
    vec3 lc = mod(fi, 2.0) < 1.0 ? vec3(1.0, 0.9, 0.78) : vec3(1.0, 0.55, 0.28);
    vec3 l = lp - vWorld;
    float dist2 = dot(l, l);
    l *= inversesqrt(dist2);
    vec3 h = normalize(l + v);
    float diff = max(dot(n, l), 0.0);
    float spec = pow(max(dot(n, h), 0.0), 48.0);
    color += lc * (tint * diff + 0.5 * spec) * (14.0 / (1.0 + dist2));
  }
  float rim = pow(1.0 - max(dot(n, v), 0.0), 3.0);
  color += rim * vec3(0.35, 0.22, 0.14) * (0.6 + 0.4 * base);
  float fog = 1.0 - exp(-0.002 * dot(uEye - vWorld, uEye - vWorld));
  color = mix(color, vec3(0.06, 0.05, 0.045), fog);
  outColor = vec4(pow(color, vec3(0.4545)), 1.0);
}`;

/** An octahedron with one flat normal per face. */
function crystal(): Float32Array {
  const corners: [number, number, number][] = [
    [1, 0, 0],
    [-1, 0, 0],
    [0, 1, 0],
    [0, -1, 0],
    [0, 0, 1],
    [0, 0, -1],
  ];
  const faces = [
    [0, 2, 4],
    [4, 2, 1],
    [1, 2, 5],
    [5, 2, 0],
    [4, 3, 0],
    [1, 3, 4],
    [5, 3, 1],
    [0, 3, 5],
  ];
  const out: number[] = [];
  for (const face of faces) {
    const [a, b, c] = face.map((index) => corners[index]!) as [number, number, number][];
    const n = normalize(add(add(a!, b!), c!));
    for (const v of [a!, b!, c!]) out.push(...v, ...n);
  }
  return new Float32Array(out);
}

type Vec3 = [number, number, number];
const add = (a: Vec3, b: Vec3): Vec3 => [a[0] + b[0], a[1] + b[1], a[2] + b[2]];
const sub = (a: Vec3, b: Vec3): Vec3 => [a[0] - b[0], a[1] - b[1], a[2] - b[2]];
const cross = (a: Vec3, b: Vec3): Vec3 => [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]];
const dot = (a: Vec3, b: Vec3) => a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
function normalize(a: Vec3): Vec3 {
  const length = Math.hypot(...a) || 1;
  return [a[0] / length, a[1] / length, a[2] / length];
}

/** Camera at `eye` looking at the origin: its axes and a view-projection matrix (column-major). */
export function camera(eye: Vec3, fovY: number, aspect: number) {
  const forward = normalize(sub([0, -0.5, 0], eye));
  const right = normalize(cross(forward, [0, 1, 0]));
  const up = cross(right, forward);
  const near = 0.1;
  const far = 100;
  const f = 1 / Math.tan(fovY / 2);
  // view (rows: right, up, -forward) then perspective
  const view = [
    right[0], up[0], -forward[0], 0,
    right[1], up[1], -forward[1], 0,
    right[2], up[2], -forward[2], 0,
    -dot(right, eye), -dot(up, eye), dot(forward, eye), 1,
  ];
  const proj = [f / aspect, 0, 0, 0, 0, f, 0, 0, 0, 0, (far + near) / (near - far), -1, 0, 0, (2 * far * near) / (near - far), 0];
  const viewProj = new Float32Array(16);
  for (let c = 0; c < 4; c += 1) {
    for (let r = 0; r < 4; r += 1) {
      let sum = 0;
      for (let k = 0; k < 4; k += 1) sum += proj[k * 4 + r]! * view[c * 4 + k]!;
      viewProj[c * 4 + r] = sum;
    }
  }
  return { forward, right, up, viewProj, tan: Math.tan(fovY / 2) };
}

export const CANNOT_BUILD =
  "This graphics card or its driver could not build the test's scene, so the test cannot run here. Updating the graphics driver may help; a very old card may not manage it at all.";

function compile(gl: WebGL2RenderingContext, vs: string, fs: string): WebGLProgram {
  const program = gl.createProgram();
  const shaders: WebGLShader[] = [];
  try {
    linkInto(gl, program, vs, fs, shaders);
  } catch (problem) {
    gl.deleteProgram(program);
    throw problem;
  } finally {
    // Attached shaders go with their program; the program keeps what it needs.
    for (const shader of shaders) gl.deleteShader(shader);
  }
  return program;
}

function linkInto(gl: WebGL2RenderingContext, program: WebGLProgram, vs: string, fs: string, shaders: WebGLShader[]): void {
  for (const [type, source] of [
    [gl.VERTEX_SHADER, vs],
    [gl.FRAGMENT_SHADER, fs],
  ] as const) {
    const shader = gl.createShader(type);
    if (!shader) throw new Error("The graphics card could not make a shader.");
    shaders.push(shader);
    gl.shaderSource(shader, source);
    gl.compileShader(shader);
    if (!gl.getShaderParameter(shader, gl.COMPILE_STATUS)) {
      throw new Error(`${CANNOT_BUILD} Details: ${gl.getShaderInfoLog(shader)?.trim() || "none given"}`);
    }
    gl.attachShader(program, shader);
  }
  gl.linkProgram(program);
  if (!gl.getProgramParameter(program, gl.LINK_STATUS)) {
    throw new Error(`${CANNOT_BUILD} Details: ${gl.getProgramInfoLog(program)?.trim() || "none given"}`);
  }
}

/** The graphics card's name as the browser gives it (some browsers give only a generic one). */
export function rendererName(gl: WebGL2RenderingContext): string {
  const info = gl.getExtension("WEBGL_debug_renderer_info");
  const name = info ? gl.getParameter(info.UNMASKED_RENDERER_WEBGL) : gl.getParameter(gl.RENDERER);
  return typeof name === "string" ? name.slice(0, 120) : "";
}

export interface Scene {
  /** Draws the scene `draws` times at `time` seconds and shows the last one. */
  frame(time: number, draws: number): void;
  /** False while the graphics card is still busy with the frame before the
   *  last: then no new frame is sent, so the browser never waits on the card
   *  and the Stop button answers at once even on a slow card. */
  ready(): boolean;
  /** Waits until the graphics card has finished everything sent so far. */
  finish(): void;
  /** Frees what the scene made; `lose` also gives up the canvas's context. */
  dispose(lose?: boolean): void;
  renderer: string;
}

export function webgl2Available(): boolean {
  try {
    const canvas = document.createElement("canvas");
    const gl = canvas.getContext("webgl2");
    if (!gl) return false;
    gl.getExtension("WEBGL_lose_context")?.loseContext();
    return true;
  } catch {
    return false;
  }
}

export function createScene(canvas: HTMLCanvasElement): Scene {
  canvas.width = RENDER_WIDTH;
  canvas.height = RENDER_HEIGHT;
  const gl = canvas.getContext("webgl2", { antialias: false, alpha: false, depth: false, powerPreference: "high-performance" });
  if (!gl) throw new Error("This browser cannot run WebGL2 here.");
  try {
    return buildScene(gl);
  } catch (problem) {
    // A shader that does not compile on this card, or no room for the
    // off-screen image: give the context back now. The browser allows only
    // a few at once, and each try at the test would otherwise keep one.
    gl.getExtension("WEBGL_lose_context")?.loseContext();
    throw problem;
  }
}

function buildScene(gl: WebGL2RenderingContext): Scene {
  const background = compile(gl, BACKGROUND_VS, BACKGROUND_FS);
  const crystals = compile(gl, CRYSTAL_VS, CRYSTAL_FS);

  const vao = gl.createVertexArray();
  gl.bindVertexArray(vao);
  const buffer = gl.createBuffer();
  gl.bindBuffer(gl.ARRAY_BUFFER, buffer);
  const mesh = crystal();
  gl.bufferData(gl.ARRAY_BUFFER, mesh, gl.STATIC_DRAW);
  gl.enableVertexAttribArray(0);
  gl.vertexAttribPointer(0, 3, gl.FLOAT, false, 24, 0);
  gl.enableVertexAttribArray(1);
  gl.vertexAttribPointer(1, 3, gl.FLOAT, false, 24, 12);
  const emptyVao = gl.createVertexArray();

  // The off-screen image every draw goes to.
  const fbo = gl.createFramebuffer();
  const color = gl.createRenderbuffer();
  const depth = gl.createRenderbuffer();
  gl.bindRenderbuffer(gl.RENDERBUFFER, color);
  gl.renderbufferStorage(gl.RENDERBUFFER, gl.RGBA8, RENDER_WIDTH, RENDER_HEIGHT);
  gl.bindRenderbuffer(gl.RENDERBUFFER, depth);
  gl.renderbufferStorage(gl.RENDERBUFFER, gl.DEPTH_COMPONENT24, RENDER_WIDTH, RENDER_HEIGHT);
  gl.bindFramebuffer(gl.FRAMEBUFFER, fbo);
  gl.framebufferRenderbuffer(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.RENDERBUFFER, color);
  gl.framebufferRenderbuffer(gl.FRAMEBUFFER, gl.DEPTH_ATTACHMENT, gl.RENDERBUFFER, depth);
  if (gl.checkFramebufferStatus(gl.FRAMEBUFFER) !== gl.FRAMEBUFFER_COMPLETE) {
    throw new Error("The graphics card could not make the off-screen image.");
  }

  const at = (program: WebGLProgram, name: string) => gl.getUniformLocation(program, name);
  const bg = {
    eye: at(background, "uEye"),
    right: at(background, "uRight"),
    up: at(background, "uUp"),
    forward: at(background, "uForward"),
    tan: at(background, "uTan"),
    aspect: at(background, "uAspect"),
    time: at(background, "uTime"),
  };
  const cr = {
    viewProj: at(crystals, "uViewProj"),
    time: at(crystals, "uTime"),
    count: at(crystals, "uCount"),
    eye: at(crystals, "uEye"),
  };
  const aspect = RENDER_WIDTH / RENDER_HEIGHT;

  function drawOnce(time: number) {
    const turn = time * 0.06;
    const eye: Vec3 = [Math.cos(turn) * 21, 6.5 + Math.sin(time * 0.15) * 1.2, Math.sin(turn) * 21];
    const cam = camera(eye, (55 * Math.PI) / 180, aspect);
    gl!.clear(gl!.DEPTH_BUFFER_BIT);
    gl!.disable(gl!.DEPTH_TEST);
    gl!.useProgram(background);
    gl!.uniform3fv(bg.eye, eye);
    gl!.uniform3fv(bg.right, cam.right);
    gl!.uniform3fv(bg.up, cam.up);
    gl!.uniform3fv(bg.forward, cam.forward);
    gl!.uniform1f(bg.tan, cam.tan);
    gl!.uniform1f(bg.aspect, aspect);
    gl!.uniform1f(bg.time, time);
    gl!.bindVertexArray(emptyVao);
    gl!.drawArrays(gl!.TRIANGLES, 0, 3);
    gl!.enable(gl!.DEPTH_TEST);
    gl!.useProgram(crystals);
    gl!.uniformMatrix4fv(cr.viewProj, false, cam.viewProj);
    gl!.uniform1f(cr.time, time);
    gl!.uniform1f(cr.count, CRYSTALS);
    gl!.uniform3fv(cr.eye, eye);
    gl!.bindVertexArray(vao);
    gl!.drawArraysInstanced(gl!.TRIANGLES, 0, 24, CRYSTALS);
  }

  // At most two frames in flight, each marked by a fence.
  const fences: WebGLSync[] = [];

  return {
    renderer: rendererName(gl),
    ready() {
      while (fences.length > 0 && gl.getSyncParameter(fences[0]!, gl.SYNC_STATUS) === gl.SIGNALED) {
        gl.deleteSync(fences.shift()!);
      }
      return fences.length < 2;
    },
    frame(time, draws) {
      gl.bindFramebuffer(gl.FRAMEBUFFER, fbo);
      gl.viewport(0, 0, RENDER_WIDTH, RENDER_HEIGHT);
      for (let i = 0; i < draws; i += 1) drawOnce(time);
      gl.bindFramebuffer(gl.READ_FRAMEBUFFER, fbo);
      gl.bindFramebuffer(gl.DRAW_FRAMEBUFFER, null);
      gl.blitFramebuffer(0, 0, RENDER_WIDTH, RENDER_HEIGHT, 0, 0, RENDER_WIDTH, RENDER_HEIGHT, gl.COLOR_BUFFER_BIT, gl.NEAREST);
      const fence = gl.fenceSync(gl.SYNC_GPU_COMMANDS_COMPLETE, 0);
      if (fence) fences.push(fence);
      gl.flush();
    },
    finish() {
      gl.finish();
    },
    dispose(lose = false) {
      for (const fence of fences) gl.deleteSync(fence);
      fences.length = 0;
      gl.deleteProgram(background);
      gl.deleteProgram(crystals);
      gl.deleteBuffer(buffer);
      gl.deleteVertexArray(vao);
      gl.deleteVertexArray(emptyVao);
      gl.deleteFramebuffer(fbo);
      gl.deleteRenderbuffer(color);
      gl.deleteRenderbuffer(depth);
      if (lose) gl.getExtension("WEBGL_lose_context")?.loseContext();
    },
  };
}
