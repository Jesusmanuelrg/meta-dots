import { TALK } from "./protocol.js";

export function createMic({ link, onEnd, notice }) {
  let talk = null; // { id, recorder }. The recorder is null while the microphone opens
  let nextId = 1;

  function stop() {
    const was = talk;
    talk = null;
    if (was?.recorder?.state === "recording") was.recorder.stop();
  }

  async function record(mine, socket, start) {
    let stream;
    try {
      stream = await navigator.mediaDevices.getUserMedia({
        audio: { channelCount: 1, echoCancellation: true, noiseSuppression: true, autoGainControl: true },
      });
      if (talk !== mine) return release(stream);
      const recorder = new MediaRecorder(stream, { mimeType: TALK.mimeType, audioBitsPerSecond: TALK.bitsPerSecond });
      const send = (data) => socket.readyState === WebSocket.OPEN && socket.send(data);
      let sent = Promise.resolve();
      recorder.ondataavailable = (event) => {
        sent = sent.then(async () => {
          const chunk = await event.data.arrayBuffer();
          if (chunk.byteLength) send(chunk);
        });
      };
      recorder.onstop = () => {
        release(stream);
        sent.then(() => send(JSON.stringify({ t: "talk", on: false, id: mine.id })));
      };
      recorder.start(TALK.chunkMs);
      mine.recorder = recorder;
      send(JSON.stringify({ t: "talk", on: true, id: mine.id, ...start }));
    } catch (error) {
      release(stream);
      if (talk !== mine) return;
      talk = null;
      onEnd();
      notice(error.name === "NotAllowedError" ? "Allow the microphone to talk" : "The microphone is not available here");
    }
  }

  return {
    stop,
    isOn: () => talk !== null,

    start(start) {
      const socket = link();
      if (talk || !socket) return false;
      talk = { id: nextId++, recorder: null };
      record(talk, socket, start);
      return true;
    },

    ended(id) {
      if (talk && talk.id !== id) return;
      stop();
      onEnd();
    },
  };
}

function release(stream) {
  stream?.getTracks().forEach((track) => track.stop());
}
