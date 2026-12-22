import { APP_AUDIO } from "./protocol.js";

const REST_AFTER_MS = 5000;
const LATE_S = 0.25;
const QUIET = 0.01;

export function createSound() {
  let audio = null; // made inside a pinch: a browser lets a page make sound only after a gesture
  let meter = null;
  let playAt = 0;
  let loudness = 0;
  let meterFrame = 0;
  let restTimer = 0;
  const playing = new Set();
  const samples = new Float32Array(512);

  // A running audio clock keeps the device busy even in silence.
  function restSoon() {
    clearTimeout(restTimer);
    restTimer = setTimeout(() => !playing.size && audio.suspend(), REST_AFTER_MS);
  }

  function measure() {
    meter.getFloatTimeDomainData(samples);
    const power = samples.reduce((sum, sample) => sum + sample * sample, 0) / samples.length;
    const level = Math.min(1, Math.sqrt(power) * 5);
    loudness += (level - loudness) * (level > loudness ? 0.5 : 0.12);
    const isOver = !playing.size && loudness < 0.01;
    if (isOver) loudness = 0;
    meterFrame = isOver ? 0 : requestAnimationFrame(measure);
  }

  return {
    loudness: () => loudness,

    wake() {
      if (typeof AudioContext === "undefined") return;
      if (!audio) {
        audio = new AudioContext({ latencyHint: "interactive" });
        meter = audio.createAnalyser();
        meter.fftSize = samples.length;
        meter.connect(audio.destination);
      }
      audio.resume();
      restSoon();
    },

    play(data) {
      const pcm = new Int16Array(data, 0, data.byteLength >> 1);
      if (!audio || !pcm.length) return;
      const wave = Float32Array.from(pcm, (value) => value / 32768);
      // Sound that arrives late catches up in the pauses.
      const isLate = playAt - audio.currentTime > LATE_S;
      if (isLate && wave.every((value) => Math.abs(value) < QUIET)) return;
      audio.resume();
      const buffer = audio.createBuffer(1, wave.length, APP_AUDIO.sampleRate);
      buffer.copyToChannel(wave, 0);
      const source = audio.createBufferSource();
      source.buffer = buffer;
      source.connect(meter);
      playAt = Math.max(playAt, audio.currentTime + APP_AUDIO.leadMs / 1000);
      source.start(playAt);
      playAt += buffer.duration;
      playing.add(source);
      source.onended = () => {
        playing.delete(source);
        restSoon();
      };
      meterFrame ||= requestAnimationFrame(measure);
    },

    drop() {
      for (const source of playing) source.stop();
      playing.clear();
      playAt = 0;
    },
  };
}
