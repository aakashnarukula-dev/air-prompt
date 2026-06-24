export interface AudioCaptureEvents {
  onChunk: (pcm: ArrayBuffer) => void;
  onError: (msg: string) => void;
}

export class AudioCapture {
  private stream: MediaStream | null = null;
  private ctx: AudioContext | null = null;
  private src: MediaStreamAudioSourceNode | null = null;
  private worklet: AudioWorkletNode | null = null;
  sampleRate = 16000;

  async start(events: AudioCaptureEvents): Promise<void> {
    try {
      this.stream = await navigator.mediaDevices.getUserMedia({
        audio: {
          channelCount: 1,
          echoCancellation: true,
          noiseSuppression: true,
          autoGainControl: true,
        },
      });
    } catch (e: any) {
      events.onError(e?.message ?? "mic permission denied");
      throw e;
    }

    const Ctx = (window as any).AudioContext || (window as any).webkitAudioContext;
    let ctx: AudioContext;
    try {
      ctx = new Ctx({ sampleRate: 16000 });
    } catch {
      ctx = new Ctx();
    }
    this.ctx = ctx;
    this.sampleRate = ctx.sampleRate;

    try {
      await ctx.audioWorklet.addModule("/pcm-worklet.js");
    } catch (e: any) {
      events.onError(`audio worklet load failed: ${e?.message ?? e}`);
      throw e;
    }

    const src = ctx.createMediaStreamSource(this.stream);
    const worklet = new AudioWorkletNode(ctx, "pcm-worklet");
    worklet.port.onmessage = (e) => events.onChunk(e.data as ArrayBuffer);
    src.connect(worklet);
    this.src = src;
    this.worklet = worklet;

    if (ctx.state === "suspended") {
      try { await ctx.resume(); } catch { /* ignore */ }
    }
  }

  stop() {
    try { this.worklet?.disconnect(); } catch { /* ignore */ }
    try { this.src?.disconnect(); } catch { /* ignore */ }
    try { this.ctx?.close(); } catch { /* ignore */ }
    this.stream?.getTracks().forEach((t) => t.stop());
    this.worklet = null;
    this.src = null;
    this.ctx = null;
    this.stream = null;
  }
}
