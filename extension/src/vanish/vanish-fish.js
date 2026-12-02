// === Orchestrator Vanish Cam: swimming fish (page world + node) ===
// Tropical fish swim across the outgoing frame. About half swim behind you
// (hidden wherever the person mask says "person", a little smaller and
// hazier) and half in front (bigger, drawn over everything), so they pass
// on both sides of you.
//
//   School        the simulation: spawn, swim, bob, leave (no DOM; tested)
//   Aquarium(gl)  draws a School: a procedural sprite atlas (2D canvas,
//                 drawn once) on a bending strip, so the tail beats

(function (root) {
  "use strict";

  const SPECIES = 4; // clownfish, blue tang, yellow tang, royal gramma

  // --------------------------------------------------------- simulation

  class School {
    constructor(opts) {
      const o = opts || {};
      this.target = o.target || 5;      // fish on screen at once
      this.rand = o.rand || Math.random;
      this.fish = [];
      this.nextSpawn = 0;
      this.t = 0;
    }

    clear() { this.fish = []; this.nextSpawn = 0; }

    // aspect = frame width / height. Positions are uv (0…1, y down); a
    // fish's length is in frame heights.
    spawn(aspect) {
      const r = this.rand;
      const behind = r() < 0.5;
      const len = behind ? 0.18 + r() * 0.1 : 0.3 + r() * 0.15;
      const dir = r() < 0.5 ? 1 : -1;
      const half = (len / 2) / aspect;
      const y0 = behind ? 0.15 + r() * 0.6 : 0.2 + r() * 0.7;
      return {
        species: Math.floor(r() * SPECIES) % SPECIES,
        behind, dir, len,
        x: dir > 0 ? -half : 1 + half,
        y0, y: y0,
        speed: (behind ? 0.04 : 0.06) + r() * 0.05, // uv x per second
        phase: r() * 6.28,
        beat: 7 + r() * 5,                         // tail beat, rad/s
        bobA: 0.01 + r() * 0.02, bobF: 0.6 + r() * 0.8, bobP: r() * 6.28,
        tilt: 0,
      };
    }

    step(dt, aspect) {
      this.t += dt;
      for (const f of this.fish) {
        f.x += f.dir * f.speed * dt;
        f.phase += f.beat * dt;
        const s = Math.sin(this.t * f.bobF + f.bobP);
        f.y = f.y0 + s * f.bobA;
        f.tilt = -Math.cos(this.t * f.bobF + f.bobP) * f.bobA * f.bobF * 2.5 * f.dir;
      }
      this.fish = this.fish.filter((f) => {
        const half = (f.len / 2) / aspect;
        return f.dir > 0 ? f.x - half <= 1 : f.x + half >= 0;
      });
      if (this.fish.length < this.target && this.t >= this.nextSpawn) {
        this.fish.push(this.spawn(aspect));
        this.nextSpawn = this.t + 0.8 + this.rand() * 2.2;
      }
    }
  }

  // ------------------------------------------------------------ sprites

  // One fish per 256×128 cell, facing right (head at x = 1).
  function drawFish(ctx, ox, oy, W, H, species) {
    const P = (x, y) => [ox + x * W, oy + y * H];
    const body = new Path2D();
    body.moveTo(...P(0.95, 0.5));
    body.bezierCurveTo(...P(0.88, 0.12), ...P(0.42, 0.08), ...P(0.22, 0.43));
    body.lineTo(...P(0.22, 0.57));
    body.bezierCurveTo(...P(0.42, 0.92), ...P(0.88, 0.88), ...P(0.95, 0.5));
    const tail = new Path2D();
    tail.moveTo(...P(0.27, 0.5));
    tail.lineTo(...P(0.03, 0.16));
    tail.quadraticCurveTo(...P(0.11, 0.5), ...P(0.03, 0.84));
    tail.closePath();
    const dorsal = new Path2D();
    dorsal.moveTo(...P(0.36, 0.3));
    dorsal.quadraticCurveTo(...P(0.5, 0.02), ...P(0.72, 0.2));
    dorsal.closePath();
    const belly = new Path2D();
    belly.moveTo(...P(0.42, 0.74));
    belly.quadraticCurveTo(...P(0.5, 0.97), ...P(0.62, 0.8));
    belly.closePath();

    const C = [
      { body: "#ff7417", fin: "#ff8c2e", edge: "#1a1a1a", tail: "#ff8c2e" },  // clownfish
      { body: "#1f5fd6", fin: "#163f99", edge: "#0a1a40", tail: "#ffd21f" },  // blue tang
      { body: "#ffd21f", fin: "#ffdf4d", edge: "#c9a200", tail: "#ffdf4d" },  // yellow tang
      { body: "#8b3fd6", fin: "#8b3fd6", edge: "#4b1d80", tail: "#ffc61a" },  // royal gramma
    ][species];

    ctx.lineJoin = "round";
    ctx.lineWidth = W * 0.012;
    ctx.strokeStyle = C.edge;
    for (const [path, fill] of [[tail, C.tail], [dorsal, C.fin], [belly, C.fin]]) {
      ctx.fillStyle = fill;
      ctx.fill(path);
      ctx.stroke(path);
    }
    ctx.fillStyle = C.body;
    ctx.fill(body);

    ctx.save();
    ctx.clip(body);
    if (species === 0) {
      // three white bands with dark edges
      for (const x of [0.33, 0.58, 0.83]) {
        ctx.fillStyle = C.edge;
        ctx.fillRect(ox + (x - 0.055) * W, oy, 0.11 * W, H);
        ctx.fillStyle = "#ffffff";
        ctx.fillRect(ox + (x - 0.04) * W, oy, 0.08 * W, H);
      }
    } else if (species === 1) {
      // the dark palette swoosh
      ctx.fillStyle = "#0b1633";
      ctx.beginPath();
      ctx.moveTo(...P(0.25, 0.42));
      ctx.bezierCurveTo(...P(0.45, 0.15), ...P(0.75, 0.2), ...P(0.85, 0.38));
      ctx.bezierCurveTo(...P(0.7, 0.3), ...P(0.5, 0.35), ...P(0.4, 0.55));
      ctx.bezierCurveTo(...P(0.6, 0.45), ...P(0.7, 0.55), ...P(0.62, 0.62));
      ctx.bezierCurveTo(...P(0.45, 0.6), ...P(0.35, 0.55), ...P(0.25, 0.42));
      ctx.fill();
    } else if (species === 3) {
      // purple head, yellow back half
      ctx.fillStyle = "#ffc61a";
      ctx.fillRect(ox, oy, 0.5 * W, H);
    }
    // light from above
    const g = ctx.createLinearGradient(0, oy, 0, oy + H);
    g.addColorStop(0, "rgba(255,255,255,0.28)");
    g.addColorStop(0.5, "rgba(255,255,255,0)");
    g.addColorStop(1, "rgba(0,0,0,0.3)");
    ctx.fillStyle = g;
    ctx.fillRect(ox, oy, W, H);
    ctx.restore();
    ctx.stroke(body);

    // eye
    const [ex, ey] = P(0.82, 0.42);
    ctx.fillStyle = "#fff";
    ctx.beginPath(); ctx.arc(ex, ey, H * 0.075, 0, 6.283); ctx.fill();
    ctx.fillStyle = "#111";
    ctx.beginPath(); ctx.arc(ex + H * 0.015, ey, H * 0.045, 0, 6.283); ctx.fill();
  }

  function atlas() {
    const CW = 256, CH = 128;
    const c = new OffscreenCanvas(CW * 2, CH * 2);
    const ctx = c.getContext("2d");
    for (let i = 0; i < SPECIES; i++) {
      const pad = 6;
      drawFish(ctx, (i % 2) * CW + pad, Math.floor(i / 2) * CH + pad, CW - 2 * pad, CH - 2 * pad, i);
    }
    return c;
  }

  // ----------------------------------------------------------- drawing

  const VS = `#version 300 es
in vec2 aV;            // s along the body (0 tail → 1 head), t across (0 top → 1 bottom)
uniform vec2 uCenter;  // uv
uniform float uLen;    // frame heights
uniform float uAspect; // w / h
uniform float uDir;
uniform float uPhase;
uniform float uTilt;
uniform vec4 uCell;    // atlas rect (u, v, w, h)
out vec2 vT;
out vec2 vUv;
void main() {
  float s = aV.x, t = aV.y;
  float L = uLen, H = uLen * 0.5;
  float tailw = pow(1.0 - s, 1.7);
  vec2 p = vec2((s - 0.5) * L, (t - 0.5) * H + sin(uPhase - s * 3.5) * H * 0.16 * tailw);
  p.x *= uDir;
  float c = cos(uTilt), sn = sin(uTilt);
  p = vec2(c * p.x - sn * p.y, sn * p.x + c * p.y);
  vec2 uv = uCenter + vec2(p.x / uAspect, p.y);
  vUv = uv;
  vT = uCell.xy + vec2(s, t) * uCell.zw;
  gl_Position = vec4(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, 0.0, 1.0);
}`;

  const FS = `#version 300 es
precision mediump float;
in vec2 vT;
in vec2 vUv;
uniform sampler2D uAtlas;
uniform sampler2D uMask;
uniform float uBehind; // 0 front, 1 behind
uniform float uNoMask;
uniform float uP;      // vanish progress: a gone person hides no fish
out vec4 o;
void main() {
  vec4 c = texture(uAtlas, vT); // premultiplied
  float person = uNoMask > 0.5 ? 1.0 : smoothstep(0.3, 0.6, texture(uMask, vUv).r);
  float k = 1.0 - uBehind * person * (1.0 - uP);
  vec3 haze = vec3(0.55, 0.7, 0.8) * c.a;
  c.rgb = mix(c.rgb, haze, uBehind * 0.18);
  o = c * k;
}`;

  function compile(gl, type, src) {
    const s = gl.createShader(type);
    gl.shaderSource(s, src);
    gl.compileShader(s);
    if (!gl.getShaderParameter(s, gl.COMPILE_STATUS)) throw new Error(gl.getShaderInfoLog(s));
    return s;
  }

  const SEGMENTS = 16;

  class Aquarium {
    constructor(gl) {
      this.gl = gl;
      const p = (this.prog = gl.createProgram());
      gl.attachShader(p, compile(gl, gl.VERTEX_SHADER, VS));
      gl.attachShader(p, compile(gl, gl.FRAGMENT_SHADER, FS));
      gl.linkProgram(p);
      if (!gl.getProgramParameter(p, gl.LINK_STATUS)) throw new Error(gl.getProgramInfoLog(p));
      this.u = {};
      for (const n of ["uCenter", "uLen", "uAspect", "uDir", "uPhase", "uTilt", "uCell", "uAtlas", "uMask", "uBehind", "uNoMask", "uP"]) {
        this.u[n] = gl.getUniformLocation(p, n);
      }
      const v = [];
      for (let i = 0; i <= SEGMENTS; i++) { const s = i / SEGMENTS; v.push(s, 0, s, 1); }
      this.strip = gl.createBuffer();
      gl.bindBuffer(gl.ARRAY_BUFFER, this.strip);
      gl.bufferData(gl.ARRAY_BUFFER, new Float32Array(v), gl.STATIC_DRAW);

      this.tex = gl.createTexture();
      gl.bindTexture(gl.TEXTURE_2D, this.tex);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR_MIPMAP_LINEAR);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
      gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL, true);
      gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, atlas());
      gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL, false);
      gl.generateMipmap(gl.TEXTURE_2D);
      this.school = new School();
    }

    // Draws the behind fish, then the front ones, over what is on the canvas.
    draw(maskTex, noMask, progress, w, h, dt) {
      const gl = this.gl;
      const aspect = w / h;
      this.school.step(dt, aspect);
      if (!this.school.fish.length) return;
      gl.useProgram(this.prog);
      gl.enable(gl.BLEND);
      gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
      gl.activeTexture(gl.TEXTURE0);
      gl.bindTexture(gl.TEXTURE_2D, this.tex);
      gl.activeTexture(gl.TEXTURE1);
      gl.bindTexture(gl.TEXTURE_2D, maskTex);
      gl.uniform1i(this.u.uAtlas, 0);
      gl.uniform1i(this.u.uMask, 1);
      gl.uniform1f(this.u.uNoMask, noMask ? 1 : 0);
      gl.uniform1f(this.u.uP, progress);
      gl.uniform1f(this.u.uAspect, aspect);
      const loc = gl.getAttribLocation(this.prog, "aV");
      gl.bindBuffer(gl.ARRAY_BUFFER, this.strip);
      gl.enableVertexAttribArray(loc);
      gl.vertexAttribPointer(loc, 2, gl.FLOAT, false, 0, 0);
      const ordered = this.school.fish.filter((f) => f.behind).concat(this.school.fish.filter((f) => !f.behind));
      for (const f of ordered) {
        gl.uniform2f(this.u.uCenter, f.x, f.y);
        gl.uniform1f(this.u.uLen, f.len);
        gl.uniform1f(this.u.uDir, f.dir);
        gl.uniform1f(this.u.uPhase, f.phase);
        gl.uniform1f(this.u.uTilt, f.tilt);
        gl.uniform4f(this.u.uCell, (f.species % 2) * 0.5, Math.floor(f.species / 2) * 0.5, 0.5, 0.5);
        gl.uniform1f(this.u.uBehind, f.behind ? 1 : 0);
        gl.drawArrays(gl.TRIANGLE_STRIP, 0, (SEGMENTS + 1) * 2);
      }
      gl.disableVertexAttribArray(loc);
      gl.disable(gl.BLEND);
    }

    clear() { this.school.clear(); }
  }

  if (typeof module === "object" && module.exports) {
    module.exports = { School };
  } else {
    const ns = root.__orcVanish || (root.__orcVanish = {});
    ns.School = School;
    ns.Aquarium = Aquarium;
  }
})(typeof globalThis !== "undefined" ? globalThis : this);
