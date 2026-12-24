/** Records the microphone at 16 kHz, the rate Whisper expects. The microphone is open only while recording. */
export class Recorder {
  private blocks: Float32Array[] = [];
  private stream: MediaStream | null = null;
  private context: AudioContext | null = null;

  async start(onLevel: (level: number) => void) {
    this.blocks = [];
    this.stream = await navigator.mediaDevices.getUserMedia({
      audio: { channelCount: 1, echoCancellation: false, noiseSuppression: true, autoGainControl: true },
    });
    this.context = new AudioContext({ sampleRate: 16000 });
    await this.context.audioWorklet.addModule("recorder.worklet.js");
    const node = new AudioWorkletNode(this.context, "recorder", { numberOfOutputs: 0 });
    let last = 0;
    let peak = 0;
    node.port.onmessage = ({ data }: MessageEvent<Float32Array>) => {
      this.blocks.push(data);
      for (const sample of data) peak = Math.max(peak, Math.abs(sample));
      if (performance.now() - last < 60) return;
      last = performance.now();
      onLevel(Math.min(1, peak * 2));
      peak = 0;
    };
    this.context.createMediaStreamSource(this.stream).connect(node);
  }

  async stop(): Promise<Float32Array> {
    this.stream?.getTracks().forEach((track) => track.stop());
    await this.context?.close().catch(() => {});
    this.stream = this.context = null;
    const audio = new Float32Array(this.blocks.reduce((n, b) => n + b.length, 0));
    let at = 0;
    for (const block of this.blocks) {
      audio.set(block, at);
      at += block.length;
    }
    this.blocks = [];
    return audio;
  }
}
