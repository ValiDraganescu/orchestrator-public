// === Orchestrator Vanish Cam: WebGL compositor (page world) ===
// Draws the outgoing camera frame: the live frame everywhere except where
// the person mask says "person", where the person dissolves (noise front,
// bottom first, with a teal edge) into the learned room. Teal particles
// lift off the dissolving front. Gone (progress 1) = live background +
// room where the person is, so lighting and noise around you stay live.
//
// One instance per wrapped camera track. Inputs:
//   setRoom(rgba, w, h)        the learned room (RGBA bytes)
//   setMask(bytes, w, h, ok)   person confidence 0…255; ok=false → no
//                              usable mask, treat the whole frame as person
//   render(source, w, h, progress, now)  source = VideoFrame / video / bitmap

(function (root) {
  "use strict";
  const ns = root.__orcVanish || (root.__orcVanish = {});

  const VS = `#version 300 es
in vec2 aPos;
out vec2 uv;
void main() {
  uv = vec2(aPos.x * 0.5 + 0.5, 0.5 - aPos.y * 0.5);
  gl_Position = vec4(aPos, 0.0, 1.0);
}`;

  const FS = `#version 300 es
precision highp float;
in vec2 uv;
out vec4 o;
uniform sampler2D uLive;
uniform sampler2D uRoom;
uniform sampler2D uMask;
uniform float uP;
uniform float uAspect;
uniform float uNoMask;
uniform float uHasRoom;

float hash(vec2 p) {
  p = fract(p * vec2(123.34, 456.21));
  p += dot(p, p + 45.32);
  return fract(p.x * p.y);
}
float noise(vec2 p) {
  vec2 i = floor(p), f = fract(p);
  vec2 u = f * f * (3.0 - 2.0 * f);
  return mix(mix(hash(i), hash(i + vec2(1, 0)), u.x),
             mix(hash(i + vec2(0, 1)), hash(i + vec2(1, 1)), u.x), u.y);
}
float fbm(vec2 p) {
  float v = 0.0, a = 0.5;
  for (int i = 0; i < 5; i++) { v += a * noise(p); p *= 2.07; a *= 0.5; }
  return v;
}
void main() {
  vec3 live = texture(uLive, uv).rgb;
  vec3 room = uHasRoom > 0.5 ? texture(uRoom, uv).rgb : live;
  float m = uNoMask > 0.5 ? 1.0 : smoothstep(0.06, 0.35, texture(uMask, uv).r);
  // dissolve front: grainy noise, biased so the bottom goes first
  float n = fbm(uv * vec2(uAspect, 1.0) * 14.0) * 0.62 + (1.0 - uv.y) * 0.38;
  float e = 0.07;
  float t = uP * (1.0 + 2.0 * e) - e;
  float gone = 1.0 - smoothstep(t - e, t, n);
  float band = 1.0 - clamp(abs(n - t) / e, 0.0, 1.0);
  float live01 = step(0.001, uP) * step(uP, 0.999);
  vec3 teal = vec3(0.25, 0.95, 0.85);
  vec3 person = mix(live, room, gone);
  person += teal * pow(band, 2.0) * live01 * 0.9;
  o = vec4(mix(live, person, m), 1.0);
}`;

  const PVS = `#version 300 es
in vec4 aP; // x, y (uv), size px, alpha
out float vA;
void main() {
  gl_Position = vec4(aP.x * 2.0 - 1.0, 1.0 - aP.y * 2.0, 0.0, 1.0);
  gl_PointSize = aP.z;
  vA = aP.w;
}`;

  const PFS = `#version 300 es
precision mediump float;
in float vA;
out vec4 o;
void main() {
  vec2 d = gl_PointCoord - 0.5;
  float r = length(d);
  float core = smoothstep(0.5, 0.15, r);
  // teal, a touch lighter in the middle; plain alpha blend so it stays
  // teal on a white wall instead of adding up to white
  o = vec4(mix(vec3(0.16, 0.86, 0.78), vec3(0.6, 1.0, 0.95), core * 0.5), smoothstep(0.5, 0.2, r) * vA);
}`;

  function compile(gl, type, src) {
    const s = gl.createShader(type);
    gl.shaderSource(s, src);
    gl.compileShader(s);
    if (!gl.getShaderParameter(s, gl.COMPILE_STATUS)) throw new Error(gl.getShaderInfoLog(s));
    return s;
  }
  function program(gl, vs, fs) {
    const p = gl.createProgram();
    gl.attachShader(p, compile(gl, gl.VERTEX_SHADER, vs));
    gl.attachShader(p, compile(gl, gl.FRAGMENT_SHADER, fs));
    gl.linkProgram(p);
    if (!gl.getProgramParameter(p, gl.LINK_STATUS)) throw new Error(gl.getProgramInfoLog(p));
    return p;
  }
  function texture(gl) {
    const t = gl.createTexture();
    gl.bindTexture(gl.TEXTURE_2D, t);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
    return t;
  }

  const MAX_PARTICLES = 3000;

  class Compositor {
    // canvas: OffscreenCanvas or HTMLCanvasElement
    constructor(canvas) {
      this.canvas = canvas;
      const gl = canvas.getContext("webgl2", {
        alpha: false, antialias: false, premultipliedAlpha: false,
        preserveDrawingBuffer: true, desynchronized: true,
      });
      if (!gl) throw new Error("webgl2 unavailable");
      this.gl = gl;
      this.prog = program(gl, VS, FS);
      this.pprog = program(gl, PVS, PFS);
      this.u = {};
      for (const n of ["uLive", "uRoom", "uMask", "uP", "uAspect", "uNoMask", "uHasRoom"]) {
        this.u[n] = gl.getUniformLocation(this.prog, n);
      }
      this.quad = gl.createBuffer();
      gl.bindBuffer(gl.ARRAY_BUFFER, this.quad);
      gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1, -1, 1, -1, -1, 1, 1, 1]), gl.STATIC_DRAW);
      this.pbuf = gl.createBuffer();
      this.pdata = new Float32Array(MAX_PARTICLES * 4);
      this.liveTex = texture(gl);
      this.roomTex = texture(gl);
      this.maskTex = texture(gl);
      this.hasRoom = false;
      this.mask = null; // { bytes, w, h }
      this.noMask = true;
      this.particles = [];
      this.lastP = 0;
      this.lastNow = null;
      this.fishOn = false;   // swimming fish (vanish-fish.js), set per frame
      this.aquarium = null;
    }

    setRoom(rgba, w, h) {
      const gl = this.gl;
      gl.bindTexture(gl.TEXTURE_2D, this.roomTex);
      gl.pixelStorei(gl.UNPACK_ALIGNMENT, 4);
      gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, w, h, 0, gl.RGBA, gl.UNSIGNED_BYTE,
        rgba instanceof Uint8Array ? rgba : new Uint8Array(rgba.buffer, rgba.byteOffset, rgba.byteLength));
      this.hasRoom = true;
    }

    setMask(bytes, w, h, ok) {
      this.noMask = !ok;
      if (!ok) return;
      const gl = this.gl;
      gl.bindTexture(gl.TEXTURE_2D, this.maskTex);
      gl.pixelStorei(gl.UNPACK_ALIGNMENT, 1);
      gl.texImage2D(gl.TEXTURE_2D, 0, gl.R8, w, h, 0, gl.RED, gl.UNSIGNED_BYTE, bytes);
      this.mask = { bytes, w, h };
    }

    get busy() { return this.particles.length > 0; }

    // Spawn particles on the person near the dissolve front (the shader's
    // front without the fbm term), moving up and outward.
    spawn(progress, dp, w, h) {
      const mask = this.mask;
      if (!mask || this.noMask) return;
      const e = 0.07;
      const t = progress * (1 + 2 * e) - e;
      const count = Math.min(220, Math.ceil(Math.abs(dp) * 9000));
      const scale = h / 720;
      for (let k = 0, tries = 0; k < count && tries < count * 25 && this.particles.length < MAX_PARTICLES; tries++) {
        const x = Math.random(), y = Math.random();
        const mx = Math.min(mask.w - 1, Math.floor(x * mask.w));
        const my = Math.min(mask.h - 1, Math.floor(y * mask.h));
        if (mask.bytes[my * mask.w + mx] < 140) continue;
        const base = 0.31 + (1 - y) * 0.38; // fbm mean ≈ 0.5 × 0.62
        if (Math.abs(base - t) > 0.12) continue;
        k++;
        this.particles.push({
          x, y,
          vx: (Math.random() - 0.35) * 0.12,
          vy: -(0.08 + Math.random() * 0.22),
          life: 0,
          ttl: 0.45 + Math.random() * 0.7,
          size: (2 + Math.random() * 4) * Math.max(0.6, scale),
          phase: Math.random() * 6.28,
        });
      }
    }

    stepParticles(dt) {
      const out = [];
      for (const p of this.particles) {
        p.life += dt;
        if (p.life >= p.ttl) continue;
        p.x += (p.vx + Math.sin(p.phase + p.life * 7) * 0.03) * dt;
        p.y += p.vy * dt;
        p.vy -= 0.05 * dt;
        out.push(p);
      }
      this.particles = out;
    }

    render(source, w, h, progress, now) {
      const gl = this.gl;
      if (this.canvas.width !== w || this.canvas.height !== h) {
        this.canvas.width = w;
        this.canvas.height = h;
      }
      const dt = this.lastNow === null ? 0 : Math.min(0.1, (now - this.lastNow) / 1000);
      this.lastNow = now;
      const dp = progress - this.lastP;
      this.lastP = progress;
      if (progress > 0 && progress < 1 && dp !== 0) this.spawn(progress, dp, w, h);
      this.stepParticles(dt);

      gl.viewport(0, 0, w, h);
      gl.disable(gl.BLEND);
      gl.useProgram(this.prog);
      gl.activeTexture(gl.TEXTURE0);
      gl.bindTexture(gl.TEXTURE_2D, this.liveTex);
      gl.pixelStorei(gl.UNPACK_ALIGNMENT, 4);
      gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, source);
      gl.activeTexture(gl.TEXTURE1);
      gl.bindTexture(gl.TEXTURE_2D, this.roomTex);
      gl.activeTexture(gl.TEXTURE2);
      gl.bindTexture(gl.TEXTURE_2D, this.maskTex);
      gl.uniform1i(this.u.uLive, 0);
      gl.uniform1i(this.u.uRoom, 1);
      gl.uniform1i(this.u.uMask, 2);
      gl.uniform1f(this.u.uP, progress);
      gl.uniform1f(this.u.uAspect, w / h);
      gl.uniform1f(this.u.uNoMask, this.noMask || !this.mask ? 1 : 0);
      gl.uniform1f(this.u.uHasRoom, this.hasRoom ? 1 : 0);
      const loc = gl.getAttribLocation(this.prog, "aPos");
      gl.bindBuffer(gl.ARRAY_BUFFER, this.quad);
      gl.enableVertexAttribArray(loc);
      gl.vertexAttribPointer(loc, 2, gl.FLOAT, false, 0, 0);
      gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4);
      gl.disableVertexAttribArray(loc);

      if (this.fishOn && ns.Aquarium) {
        if (!this.aquarium) this.aquarium = new ns.Aquarium(gl);
        this.aquarium.draw(this.maskTex, this.noMask || !this.mask, progress, w, h, dt);
      } else if (this.aquarium) {
        this.aquarium.clear();
      }

      const n = this.particles.length;
      if (n > 0) {
        const d = this.pdata;
        for (let i = 0; i < n; i++) {
          const p = this.particles[i];
          const fade = 1 - p.life / p.ttl;
          d[i * 4] = p.x; d[i * 4 + 1] = p.y; d[i * 4 + 2] = p.size; d[i * 4 + 3] = fade * 0.9;
        }
        gl.useProgram(this.pprog);
        gl.enable(gl.BLEND);
        gl.blendFunc(gl.SRC_ALPHA, gl.ONE_MINUS_SRC_ALPHA);
        const pl = gl.getAttribLocation(this.pprog, "aP");
        gl.bindBuffer(gl.ARRAY_BUFFER, this.pbuf);
        gl.bufferData(gl.ARRAY_BUFFER, d.subarray(0, n * 4), gl.STREAM_DRAW);
        gl.enableVertexAttribArray(pl);
        gl.vertexAttribPointer(pl, 4, gl.FLOAT, false, 0, 0);
        gl.drawArrays(gl.POINTS, 0, n);
        gl.disableVertexAttribArray(pl);
        gl.disable(gl.BLEND);
      }
    }
  }

  ns.Compositor = Compositor;
})(typeof globalThis !== "undefined" ? globalThis : this);
