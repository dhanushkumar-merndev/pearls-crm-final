// Reception ding (owner 05/12/2026): a short two-tone sound when a new notification arrives while the
// CRM is open, so the desk hears a new booking or check-in without watching the bell. Made with Web
// Audio (no sound file). Browsers allow sound only after the person has clicked on the page once, so
// the first click "unlocks" it. Only one open tab rings for the same notification. Can be muted
// (this browser only).

const MUTE_KEY = "pearl.ding";
const LAST_KEY = "pearl.ding.last";

let ctx: AudioContext | null = null;

function audio(): AudioContext | null {
  if (typeof window === "undefined" || !("AudioContext" in window)) return null;
  ctx ??= new AudioContext();
  return ctx;
}

/** Call once on the page: the first click or key press lets the browser play the ding later. */
export function unlockDingOnFirstGesture(): () => void {
  const unlock = () => void audio()?.resume().catch(() => undefined);
  window.addEventListener("pointerdown", unlock, { once: true });
  window.addEventListener("keydown", unlock, { once: true });
  return () => {
    window.removeEventListener("pointerdown", unlock);
    window.removeEventListener("keydown", unlock);
  };
}

export function dingMuted(): boolean {
  try {
    return window.localStorage.getItem(MUTE_KEY) === "off";
  } catch {
    return false;
  }
}

export function setDingMuted(muted: boolean) {
  try {
    if (muted) window.localStorage.setItem(MUTE_KEY, "off");
    else window.localStorage.removeItem(MUTE_KEY);
  } catch {
    // Private window: stays as it is.
  }
}

/** First tab to see this notification claims it; the others stay quiet. */
function claim(id: string): boolean {
  try {
    if (window.localStorage.getItem(LAST_KEY) === id) return false;
    window.localStorage.setItem(LAST_KEY, id);
  } catch {
    // No storage: ring anyway.
  }
  return true;
}

function tone(c: AudioContext, freq: number, start: number, length: number) {
  const osc = c.createOscillator();
  const gain = c.createGain();
  osc.type = "sine";
  osc.frequency.value = freq;
  gain.gain.setValueAtTime(0, start);
  gain.gain.linearRampToValueAtTime(0.25, start + 0.02);
  gain.gain.exponentialRampToValueAtTime(0.001, start + length);
  osc.connect(gain).connect(c.destination);
  osc.start(start);
  osc.stop(start + length + 0.05);
}

/** Rings once for notification [id] unless muted or another tab already did. Returns true when it rang. */
export function ding(id: string, force = false): boolean {
  if (!force && (dingMuted() || !claim(id))) return false;
  const c = audio();
  if (!c || c.state !== "running") return false;
  const now = c.currentTime;
  tone(c, 880, now, 0.35);
  tone(c, 1318.5, now + 0.18, 0.5);
  return true;
}
