import { PICTURE } from "./protocol.js";

// The glasses' camera. It is on from open() to take() or close(), and `video` shows what it sees.
export function createCamera(video) {
  let stream = null;
  let turn = 0; // counts openings, so that one closed while it was opening stays closed

  function close() {
    turn++;
    stream?.getTracks().forEach((track) => track.stop());
    stream = null;
    video.srcObject = null;
  }

  return {
    close,

    // Throws when the wearer or the browser refuses.
    async open() {
      close();
      const mine = turn;
      // The two sizes the glasses have are 480x640 and 720x1280.
      const opened = await navigator.mediaDevices.getUserMedia({ video: { width: { ideal: 720 }, height: { ideal: 1280 }, frameRate: { ideal: 15 } } });
      if (turn !== mine) return opened.getTracks().forEach((track) => track.stop());
      stream = opened;
      video.srcObject = opened;
      await video.play();
    },

    // What the camera sees now, as a JPEG in base64, and the camera goes off. null before its first frame.
    take() {
      if (!stream || !video.videoWidth) return null;
      const canvas = document.createElement("canvas");
      const scale = Math.min(1, PICTURE.longSide / Math.max(video.videoWidth, video.videoHeight));
      canvas.width = Math.round(video.videoWidth * scale);
      canvas.height = Math.round(video.videoHeight * scale);
      canvas.getContext("2d").drawImage(video, 0, 0, canvas.width, canvas.height);
      close();
      return canvas.toDataURL("image/jpeg", PICTURE.quality).split(",")[1];
    },
  };
}
