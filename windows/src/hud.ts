import type { Api } from "../electron/preload";

const { onHud } = (window as unknown as { lahlah: Api }).lahlah;
const pill = document.getElementById("pill")!;
const label = document.getElementById("label")!;
const bars = [...document.querySelectorAll<HTMLElement>("#bars i")];
const WEIGHTS = [0.45, 0.8, 1, 0.8, 0.45];

onHud((state) => {
  if (state.kind === "hidden") return;
  pill.className = state.kind;
  if (state.kind === "starting") label.textContent = "Starting…";
  else if (state.kind === "writing") label.textContent = "Writing…";
  else if (state.kind === "message") label.textContent = state.text;
  else {
    label.textContent = state.held ? "Listening. Let go to finish" : "Listening. Esc to cancel";
    bars.forEach((bar, i) => (bar.style.height = `${4 + 18 * state.level * WEIGHTS[i]}px`));
  }
});
