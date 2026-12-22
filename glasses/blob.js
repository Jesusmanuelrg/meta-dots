// Draws one bot's character from its look (BotLook in protocol.js): an outline given as a reach in every direction,
// two eyes given as rounded bars, and a colour. The body is a fan of triangles from its middle to the outline, lit as
// a solid that rises from the outline towards the middle, which is what makes it look round. Only the body's own
// pixels are shaded, and the middle-to-edge share each needs is what the fan interpolates anyway.
import { LOOK } from "./protocol.js";

const VERTEX = `
precision highp float;
attribute vec4 rim;       // direction x, y, the reach, and how fast the reach changes there, as a share of it
attribute float atEdge;   // 0 in the middle, 1 on the outline
uniform float pixel;      // one pixel, in halves of the square
uniform vec2 stretch;     // the body, wider and taller
uniform vec2 ripple;      // how much the outline moves, and where it is in the movement
uniform vec2 lean;        // cosine and sine
uniform float lift;
varying vec2 at;
varying mediump vec3 slope;
varying float inward;
varying float edgePixels;
void main() {
  float reach = rim.z * (1.0 + ripple.x * sin(atan(rim.y, rim.x) * 3.0 + ripple.y));
  inward = atEdge * (1.0 + 2.0 * pixel / reach); // a little past the outline, for its soft edge
  edgePixels = reach / pixel;
  slope = rim.xyw;
  at = rim.xy * reach * inward;
  vec2 p = at * stretch;
  p = vec2(p.x * lean.x - p.y * lean.y, p.x * lean.y + p.y * lean.x + lift);
  gl_Position = vec4(p.x, -p.y, 0.0, 1.0);
}`;

const FRAGMENT = `
precision highp float;
varying vec2 at;
varying mediump vec3 slope;
varying float inward;
varying float edgePixels;
uniform float pixel;
uniform mediump vec3 tint;
uniform mediump vec3 eyeTint;
uniform vec4 eyes[2];     // x, y, half the bar's straight part, half its width
uniform vec2 eyeAxis[2];
const mediump vec3 LIGHT = vec3(-0.4198, -0.5797, 0.6997);
void main() {
  mediump float body = clamp(0.5 - 0.5 * (inward - 1.0) * edgePixels, 0.0, 1.0);
  mediump float i = min(inward, 1.0);
  // The slope of the solid: outwards, turned by how fast the reach changes. That counts less towards the middle, or
  // every small dent in the outline would show as a crease running to the centre.
  mediump vec2 down = normalize(slope.xy - slope.z * i * i * i * vec2(-slope.y, slope.x));
  mediump float steep = pow(i, 2.4) * 0.92;
  mediump vec3 normal = vec3(down * steep, sqrt(1.0 - steep * steep));
  mediump float facing = dot(normal, LIGHT);
  mediump float lit = max(facing, 0.0);
  mediump float shine = pow(max(2.0 * facing * normal.z - LIGHT.z, 0.0), 34.0);
  mediump float edgeLight = (1.0 - normal.z) * (1.0 - normal.z);
  mediump vec3 colour = tint * (0.46 + 0.62 * lit + 0.22 * edgeLight) + 0.5 * shine;
  for (int k = 0; k < 2; k++) {
    vec2 e = at - eyes[k].xy;
    vec2 own = vec2(dot(e, eyeAxis[k]), dot(e, vec2(-eyeAxis[k].y, eyeAxis[k].x)));
    float outside = length(vec2(max(abs(own.x) - eyes[k].z, 0.0), own.y)) - eyes[k].w;
    colour = mix(colour, eyeTint * (0.86 + 0.14 * lit), clamp(0.5 - 0.5 * outside / pixel, 0.0, 1.0));
  }
  gl_FragColor = vec4(colour * body, 1.0);
}`;

const UNIFORMS = ["pixel", "stretch", "ripple", "lean", "lift", "tint", "eyeTint", "eyes", "eyeAxis"];
const NO_EYE = { x: 9, y: 9, length: 0, width: 0, angle: 0 }; // far off the body
const FAST_MS = 33;
const SLOW_MS = 66;
const BLINK = 0.08; // seconds, to shut and again to open

// Per triangle: the middle, and two neighbouring points of the outline. Each vertex is `rim` and `atEdge`.
function fan(outline) {
  const n = LOOK.angles;
  const reach = (step) => {
    const from = Math.floor(step);
    return outline[(from + n) % n] * (1 - step + from) + outline[(from + 1 + n) % n] * (step - from);
  };
  const wide = 0.025 * n; // the change of the reach is taken over a wide step, which hides small dents
  const rim = (step) => {
    const angle = (2 * Math.PI * step) / n;
    const change = (reach(step + wide) - reach(step - wide)) / (0.05 * 2 * Math.PI);
    return [Math.cos(angle), Math.sin(angle), reach(step), change / Math.max(reach(step), 0.01)];
  };
  return new Float32Array(outline.flatMap((_, step) => [...rim(step + 0.5), 0, ...rim(step), 1, ...rim(step + 1), 1]));
}

// null when this browser has no WebGL.
export function createBlob(canvas) {
  const gl = canvas.getContext("webgl", { antialias: false, alpha: false, depth: false, stencil: false, powerPreference: "low-power" });
  if (!gl) return null;
  const program = gl.createProgram();
  for (const [type, source] of [[gl.VERTEX_SHADER, VERTEX], [gl.FRAGMENT_SHADER, FRAGMENT]]) {
    const shader = gl.createShader(type);
    gl.shaderSource(shader, source);
    gl.compileShader(shader);
    gl.attachShader(program, shader);
  }
  gl.bindAttribLocation(program, 0, "rim");
  gl.bindAttribLocation(program, 1, "atEdge");
  gl.linkProgram(program);
  if (!gl.getProgramParameter(program, gl.LINK_STATUS)) return null;
  gl.useProgram(program);
  gl.bindBuffer(gl.ARRAY_BUFFER, gl.createBuffer());
  gl.enableVertexAttribArray(0);
  gl.enableVertexAttribArray(1);
  gl.vertexAttribPointer(0, 4, gl.FLOAT, false, 20, 0);
  gl.vertexAttribPointer(1, 1, gl.FLOAT, false, 20, 16);
  gl.clearColor(0, 0, 0, 1);
  const uniform = Object.fromEntries(UNIFORMS.map((name) => [name, gl.getUniformLocation(program, name)]));
  const still = matchMedia("(prefers-reduced-motion: reduce)").matches;
  let eyes = null; // null while there is nothing to draw
  let blinkAt = 0;

  return {
    show(look) {
      eyes = look ? [0, 1].map((i) => look.eyes[i] ?? NO_EYE) : null;
      if (!look) return;
      gl.bufferData(gl.ARRAY_BUFFER, fan(look.outline), gl.STATIC_DRAW);
      const [r, g, b] = [1, 3, 5].map((at) => parseInt(look.color.slice(at, at + 2), 16) / 255);
      // A black or dark grey body would not show on a display that adds light, so it is drawn light. A light body,
      // drawn so or light in the app, has dark eyes.
      const dark = Math.max(r, g, b) < 0.35;
      const light = dark || Math.min(r, g, b) > 0.75;
      gl.uniform3fv(uniform.tint, dark ? [0.93, 0.93, 0.95] : [r, g, b]);
      gl.uniform3fv(uniform.eyeTint, light ? [0.02, 0.02, 0.03] : [1, 1, 1]);
      gl.uniform2fv(uniform.eyeAxis, eyes.flatMap((eye) => [Math.cos(eye.angle), Math.sin(eye.angle)]));
    },

    // mood: "idle", "listening", "thinking" or "speaking". voice: 0 to 1, how loud the bot is right now. side: of the
    // picture, in pixels. Returns how many milliseconds this frame can stay.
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
      // It breathes, and squashes with the voice like something soft.
      const breath = Math.sin(seconds * (thinking ? 4.6 : 1.7)) * (thinking ? 0.02 : 0.012);
      gl.uniform2f(uniform.stretch, 1 + breath + voice * 0.06, 1 - breath + voice * 0.1);
      gl.uniform2f(uniform.ripple, thinking ? 0.022 : 0.006 + voice * 0.02, seconds * (thinking ? 5 : 1.3));
      // It floats, a little up and down and from side to side.
      const float = still ? 0 : Math.cos((seconds * Math.PI) / 3);
      gl.uniform2f(uniform.lean, Math.cos(0.021 * float), -Math.sin(0.021 * float));
      gl.uniform1f(uniform.lift, 0.02 * -float);
      // It looks around now and then, up while it thinks, and straight at the wearer while it listens.
      const gazeX = listening ? 0 : Math.sin(seconds * 0.63) * Math.max(Math.sin(seconds * 0.21), 0) * 0.05;
      const gazeY = thinking ? -0.05 + Math.sin(seconds * 2.6) * 0.015 : listening ? 0 : Math.sin(seconds * 0.47) * 0.02;
      if (seconds > blinkAt + 2 * BLINK) blinkAt = seconds + 2.2 + Math.random() * 3.5;
      const open = listening ? 1.1 : Math.min(Math.abs(seconds - blinkAt) / BLINK, 1);
      gl.uniform4fv(
        uniform.eyes,
        eyes.flatMap((eye) => [
          eye.x + gazeX,
          eye.y + gazeY,
          Math.max((eye.length / 2) * open - eye.width / 2, 0),
          (eye.width / 2) * Math.min(open * 3, 1),
        ]),
      );
      gl.drawArrays(gl.TRIANGLES, 0, LOOK.angles * 3);
      if (thinking || mood === "speaking") return FAST_MS;
      const toBlink = listening ? Infinity : (blinkAt - BLINK - seconds) * 1000;
      return toBlink < 1 ? FAST_MS : Math.min(SLOW_MS, toBlink);
    },
  };
}
