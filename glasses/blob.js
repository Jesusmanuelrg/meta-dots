import { LOOK } from "./protocol.js";

const VERTEX = `
precision highp float;
attribute vec4 rim;
attribute float atEdge;
uniform float pixel;
uniform vec2 stretch;
uniform vec2 ripple;
uniform vec2 lean;
uniform float lift;
varying vec2 at;
varying mediump vec3 slope;
varying float inward;
varying float edgePixels;
void main() {
  float reach = rim.z * (1.0 + ripple.x * sin(atan(rim.y, rim.x) * 3.0 + ripple.y));
  inward = atEdge * (1.0 + 2.0 * pixel / reach);
  edgePixels = reach / pixel;
  slope = rim.xyw;
  at = rim.xy * reach * inward;
  vec2 p = at * stretch;
  p = vec2(p.x * lean.x - p.y * lean.y, p.x * lean.y + p.y * lean.x + lift);
  gl_Position = vec4(p.x, -p.y, 0.0, 1.0);
}`;

const SOLID = `
precision highp float;
varying vec2 at;
varying mediump vec3 slope;
varying float inward;
varying float edgePixels;
uniform float pixel;
uniform vec4 eyes[2];
uniform vec2 eyeAxis[2];
const mediump vec3 LIGHT = vec3(-0.4198, -0.5797, 0.6997);
mediump vec3 normalAt(mediump float i) {
  mediump vec2 down = normalize(slope.xy - slope.z * i * i * i * vec2(-slope.y, slope.x));
  mediump float steep = pow(i, 2.4) * 0.92;
  return vec3(down * steep, sqrt(1.0 - steep * steep));
}
mediump float brightness(mediump vec3 normal, mediump float facing) {
  return 0.46 + 0.62 * max(facing, 0.0) + 0.22 * (1.0 - normal.z) * (1.0 - normal.z);
}
float outsideEye(vec2 p, vec4 eye, vec2 axis) {
  vec2 e = p - eye.xy;
  return length(vec2(max(abs(dot(e, axis)) - eye.z, 0.0), dot(e, vec2(-axis.y, axis.x)))) - eye.w;
}`;

const PLAIN = `${SOLID}
uniform mediump vec3 tint;
uniform mediump vec3 eyeTint;
void main() {
  mediump float body = clamp(0.5 - 0.5 * (inward - 1.0) * edgePixels, 0.0, 1.0);
  mediump vec3 normal = normalAt(min(inward, 1.0));
  mediump float facing = dot(normal, LIGHT);
  mediump float shine = pow(max(2.0 * facing * normal.z - LIGHT.z, 0.0), 34.0);
  mediump vec3 colour = tint * brightness(normal, facing) + 0.5 * shine;
  for (int k = 0; k < 2; k++) {
    float outside = outsideEye(at, eyes[k], eyeAxis[k]);
    colour = mix(colour, eyeTint * (0.86 + 0.14 * max(facing, 0.0)), clamp(0.5 - 0.5 * outside / pixel, 0.0, 1.0));
  }
  gl_FragColor = vec4(colour * body, 1.0);
}`;

const SKINNED = `${SOLID}
uniform sampler2D skin;
uniform mediump float sharpen;
uniform mediump float lighten;
uniform vec2 gaze;
uniform vec4 wholeEyes[2];
const float EYE_EDGE = 0.03;
void main() {
  mediump float i = min(inward, 1.0);
  vec2 p = at - gaze * (1.0 - i * i);
  mediump vec4 own = texture2D(skin, p * 0.5 + 0.5);
  mediump float body = clamp(0.5 + (texture2D(skin, at * 0.5 + 0.5).a - 0.5) * sharpen, 0.0, 1.0);
  mediump vec3 colour = own.rgb;
  for (int k = 0; k < 2; k++) {
    float whole = outsideEye(p, wholeEyes[k], eyeAxis[k]) - EYE_EDGE;
    float shut = outsideEye(p, eyes[k], eyeAxis[k]) - EYE_EDGE * eyes[k].w / wholeEyes[k].w;
    vec2 across = vec2(-eyeAxis[k].y, eyeAxis[k].x);
    float side = dot(p - wholeEyes[k].xy, across), reach = wholeEyes[k].w + 2.5 * EYE_EDGE;
    vec2 beside = p - across * side;
    mediump vec3 lid = mix(texture2D(skin, (beside - across * reach) * 0.5 + 0.5).rgb, texture2D(skin, (beside + across * reach) * 0.5 + 0.5).rgb, clamp(0.5 + 0.5 * side / reach, 0.0, 1.0));
    colour = mix(colour, lid, clamp(0.5 - 0.5 * whole / pixel, 0.0, 1.0) * clamp(0.5 + 0.5 * shut / pixel, 0.0, 1.0));
  }
  mediump vec3 normal = normalAt(i);
  colour = mix(colour, vec3(brightness(normal, dot(normal, LIGHT))), lighten);
  gl_FragColor = vec4(colour * body, 1.0);
}`;

const NO_EYE = { x: 9, y: 9, length: 0.1, width: 0.1, angle: 0 };
const FAST_MS = 33;
const SLOW_MS = 66;
const BLINK = 0.08;

function fan(outline) {
  const n = LOOK.angles;
  const reach = (step) => {
    const from = Math.floor(step);
    return outline[(from + n) % n] * (1 - step + from) + outline[(from + 1 + n) % n] * (step - from);
  };
  const wide = 0.025 * n;
  const rim = (step) => {
    const angle = (2 * Math.PI * step) / n;
    const change = (reach(step + wide) - reach(step - wide)) / (0.05 * 2 * Math.PI);
    return [Math.cos(angle), Math.sin(angle), reach(step), change / Math.max(reach(step), 0.01)];
  };
  return new Float32Array(outline.flatMap((_, step) => [...rim(step + 0.5), 0, ...rim(step), 1, ...rim(step + 1), 1]));
}

function link(gl, fragment) {
  const program = gl.createProgram();
  for (const [type, source] of [[gl.VERTEX_SHADER, VERTEX], [gl.FRAGMENT_SHADER, fragment]]) {
    const shader = gl.createShader(type);
    gl.shaderSource(shader, source);
    gl.compileShader(shader);
    gl.attachShader(program, shader);
  }
  gl.bindAttribLocation(program, 0, "rim");
  gl.bindAttribLocation(program, 1, "atEdge");
  gl.linkProgram(program);
  if (!gl.getProgramParameter(program, gl.LINK_STATUS)) return null;
  const at = {};
  for (let i = 0; i < gl.getProgramParameter(program, gl.ACTIVE_UNIFORMS); i++) {
    const name = gl.getActiveUniform(program, i).name.replace("[0]", "");
    at[name] = gl.getUniformLocation(program, name);
  }
  return { program, at };
}

const decode = (base64) =>
  createImageBitmap(new Blob([Uint8Array.from(atob(base64), (c) => c.charCodeAt(0))], { type: "image/png" }), {
    premultiplyAlpha: "none",
    colorSpaceConversion: "none",
  });

export function createBlob(canvas) {
  const gl = canvas.getContext("webgl", { antialias: false, alpha: false, depth: false, stencil: false, powerPreference: "low-power" });
  if (!gl) return null;
  const plain = link(gl, PLAIN);
  if (!plain) return null;
  let skinned = null;
  gl.bindBuffer(gl.ARRAY_BUFFER, gl.createBuffer());
  gl.enableVertexAttribArray(0);
  gl.enableVertexAttribArray(1);
  gl.vertexAttribPointer(0, 4, gl.FLOAT, false, 20, 0);
  gl.vertexAttribPointer(1, 1, gl.FLOAT, false, 20, 16);
  gl.clearColor(0, 0, 0, 1);
  const still = matchMedia("(prefers-reduced-motion: reduce)").matches;
  let wanted = null;
  let uniform = plain.at;
  let eyes = null;
  let skinSide = 0;
  let blinkAt = 0;

  const eyeBars = (gazeX, gazeY, open) =>
    eyes.flatMap((eye) => [
      eye.x + gazeX,
      eye.y + gazeY,
      Math.max((eye.length / 2) * open - eye.width / 2, 0),
      (eye.width / 2) * Math.min(open * 3, 1),
    ]);

  function dress(look, picture) {
    if (picture && !skinned) {
      skinned = link(gl, SKINNED);
      gl.bindTexture(gl.TEXTURE_2D, gl.createTexture());
      for (const side of [gl.TEXTURE_WRAP_S, gl.TEXTURE_WRAP_T]) gl.texParameteri(gl.TEXTURE_2D, side, gl.CLAMP_TO_EDGE);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
    }
    const { program, at } = (picture && skinned) || plain;
    uniform = at;
    gl.useProgram(program);
    skinSide = uniform === plain.at ? 0 : picture.width;
    eyes = [0, 1].map((i) => look.eyes[i] ?? NO_EYE);
    const [r, g, b] = [1, 3, 5].map((from) => parseInt(look.color.slice(from, from + 2), 16) / 255);
    // A black or dark grey body would not show on a display that adds light, so it is drawn light, with dark eyes.
    const dark = Math.max(r, g, b) < 0.35;
    gl.uniform2fv(uniform.eyeAxis, eyes.flatMap((eye) => [Math.cos(eye.angle), Math.sin(eye.angle)]));
    if (skinSide) {
      gl.bufferData(gl.ARRAY_BUFFER, fan(look.outline.map((reach) => reach * 1.05)), gl.STATIC_DRAW);
      gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, picture);
      gl.uniform1f(uniform.lighten, dark ? 0.3 : 0);
      gl.uniform4fv(uniform.wholeEyes, eyeBars(0, 0, 1));
    } else {
      gl.bufferData(gl.ARRAY_BUFFER, fan(look.outline), gl.STATIC_DRAW);
      gl.uniform3fv(uniform.tint, dark ? [0.93, 0.93, 0.95] : [r, g, b]);
      gl.uniform3fv(uniform.eyeTint, dark || look.darkEyes ? [0.02, 0.02, 0.03] : [1, 1, 1]);
    }
  }

  return {
    show(look) {
      if (look === wanted) return;
      wanted = look;
      if (!look) eyes = null;
      else if (!look.skin) dress(look);
      else {
        decode(look.skin).then(
          (picture) => look === wanted && dress(look, picture),
          () => look === wanted && dress(look),
        );
      }
    },

    draw(seconds, mood, voice, side) {
      if (canvas.width !== side) {
        canvas.width = canvas.height = side;
        gl.viewport(0, 0, side, side);
      }
      gl.clear(gl.COLOR_BUFFER_BIT);
      if (!eyes) return SLOW_MS;
      const thinking = mood === "thinking";
      const listening = mood === "listening";
      gl.uniform1f(uniform.pixel, 2 / side);
      const breath = Math.sin(seconds * (thinking ? 4.6 : 1.7)) * (thinking ? 0.02 : 0.012);
      gl.uniform2f(uniform.stretch, 1 + breath + voice * 0.06, 1 - breath + voice * 0.1);
      gl.uniform2f(uniform.ripple, thinking ? 0.022 : 0.006 + voice * 0.02, seconds * (thinking ? 5 : 1.3));
      const float = still ? 0 : Math.cos((seconds * Math.PI) / 3);
      gl.uniform2f(uniform.lean, Math.cos(0.021 * float), -Math.sin(0.021 * float));
      gl.uniform1f(uniform.lift, 0.02 * -float);
      const gazeX = listening ? 0 : Math.sin(seconds * 0.63) * Math.max(Math.sin(seconds * 0.21), 0) * 0.05;
      const gazeY = thinking ? -0.05 + Math.sin(seconds * 2.6) * 0.015 : listening ? 0 : Math.sin(seconds * 0.47) * 0.02;
      if (seconds > blinkAt + 2 * BLINK) blinkAt = seconds + 2.2 + Math.random() * 3.5;
      const open = listening ? 1.1 : Math.min(Math.abs(seconds - blinkAt) / BLINK, 1);
      if (skinSide) {
        gl.uniform2f(uniform.gaze, gazeX, gazeY);
        gl.uniform1f(uniform.sharpen, Math.max((2 * side) / skinSide, 1));
      }
      gl.uniform4fv(uniform.eyes, skinSide ? eyeBars(0, 0, Math.min(open, 1)) : eyeBars(gazeX, gazeY, open));
      gl.drawArrays(gl.TRIANGLES, 0, LOOK.angles * 3);
      if (thinking || mood === "speaking") return FAST_MS;
      const toBlink = listening ? Infinity : (blinkAt - BLINK - seconds) * 1000;
      return toBlink < 1 ? FAST_MS : Math.min(SLOW_MS, toBlink);
    },
  };
}
