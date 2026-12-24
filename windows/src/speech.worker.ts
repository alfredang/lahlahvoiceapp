// Runs Whisper on this PC, off the interface thread. Audio comes in as 16 kHz samples; only text goes out.
import { env, pipeline, type AutomaticSpeechRecognitionPipeline } from "@huggingface/transformers";
import { MODELS, type ModelId } from "../core/types";

export type ToWorker =
  | { type: "load"; model: ModelId }
  | { type: "transcribe"; id: number; model: ModelId; language: string; audio: Float32Array };
export type FromWorker =
  | { type: "progress"; model: ModelId; loaded: number; total: number }
  | { type: "ready"; model: ModelId }
  | { type: "failed"; model: ModelId; message: string }
  | { type: "text"; id: number; text: string }
  | { type: "error"; id: number; message: string };

env.allowLocalModels = false;
env.useBrowserCache = true; // the model is downloaded once and kept
const wasm = env.backends.onnx.wasm!;
wasm.wasmPaths = "app://lahlah/ort/";
wasm.numThreads = Math.max(1, Math.min(8, Math.floor(navigator.hardwareConcurrency / 2)));

const post = (message: FromWorker) => self.postMessage(message);

let current: { model: ModelId; ready: Promise<AutomaticSpeechRecognitionPipeline> } | null = null;

function load(model: ModelId) {
  if (current?.model === model) return current.ready;
  const old = current?.ready;
  const files = new Map<string, { loaded: number; total: number }>();
  const ready = (async () => {
    await old?.then((p) => p.dispose()).catch(() => {});
    return (await pipeline("automatic-speech-recognition", MODELS[model].repo, {
      device: "wasm",
      dtype: "q8",
      progress_callback: (p: any) => {
        if (p.status !== "progress" || !p.total) return;
        files.set(p.file, { loaded: p.loaded, total: p.total });
        const all = [...files.values()];
        post({ type: "progress", model, loaded: all.reduce((n, f) => n + f.loaded, 0), total: all.reduce((n, f) => n + f.total, 0) });
      },
    })) as AutomaticSpeechRecognitionPipeline;
  })();
  current = { model, ready };
  ready.then(
    () => post({ type: "ready", model }),
    (error) => {
      if (current?.ready === ready) current = null; // so the next try downloads again
      post({ type: "failed", model, message: String(error?.message ?? error) });
    },
  );
  return ready;
}

self.onmessage = async ({ data }: MessageEvent<ToWorker>) => {
  if (data.type === "load") return void load(data.model).catch(() => {});
  try {
    const recognise = await load(data.model);
    const long = data.audio.length > 29 * 16000;
    const output = await recognise(data.audio, {
      language: data.language,
      task: "transcribe",
      ...(long ? { chunk_length_s: 30, stride_length_s: 5 } : {}),
    });
    post({ type: "text", id: data.id, text: Array.isArray(output) ? output.map((o) => o.text).join(" ") : output.text });
  } catch (error: any) {
    post({ type: "error", id: data.id, message: String(error?.message ?? error) });
  }
};
