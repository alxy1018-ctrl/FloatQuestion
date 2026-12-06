import { image } from '@kit.ImageKit';

export type QuestionRecordStatus = 'capturing' | 'solving' | 'done' | 'error';

export interface CropRect {
  left: number;
  top: number;
  width: number;
  height: number;
}

export interface SolvedAnswer {
  shortAnswer: string;
  answer: string;
  questionText: string;
  analysis: string;
  reasoning?: string;
  usedWebSearch?: boolean;
}

export interface QuestionRecord {
  id: string;
  sequence: number;
  createdAt: number;
  source: 'ball' | 'trial' | 'sample';
  status: QuestionRecordStatus;
  statusMessage: string;
  imageWidth?: number;
  imageHeight?: number;
  screenshot?: image.PixelMap;
  cropRect?: CropRect;
  answer?: SolvedAnswer;
  modelName?: string;
  elapsedMs?: number;
}

export class SolveCancelSignal {
  private canceled: boolean = false;
  private listeners: Array<() => void> = [];

  isCanceled(): boolean {
    return this.canceled;
  }

  cancel(): void {
    if (this.canceled) {
      return;
    }
    this.canceled = true;
    const pending: Array<() => void> = this.listeners;
    this.listeners = [];
    for (let index = 0; index < pending.length; index++) {
      try {
        pending[index]();
      } catch (_error) {
        // Ignore individual listener failures so remaining cancel callbacks still run.
      }
    }
  }

  onCancel(listener: () => void): void {
    if (this.canceled) {
      try {
        listener();
      } catch (_error) {
        // Ignore listener failure on an already-canceled signal.
      }
      return;
    }
    this.listeners.push(listener);
  }

  offCancel(listener: () => void): void {
    if (this.listeners.length === 0) {
      return;
    }
    const remaining: Array<() => void> = [];
    for (let index = 0; index < this.listeners.length; index++) {
      if (this.listeners[index] !== listener) {
        remaining.push(this.listeners[index]);
      }
    }
    this.listeners = remaining;
  }
}

export interface SolveOptions {
  cropRect?: CropRect;
  signal?: SolveCancelSignal;
  onProgress?: (partial: SolvedAnswer) => void;
  onStatusHint?: (hint: string) => void;
}

export interface QuestionSolver {
  readonly name: string;
  solve(screenshot: image.PixelMap | undefined, sequence: number, options?: SolveOptions): Promise<SolvedAnswer>;
}

export interface ConnectionTestResult {
  ok: boolean;
  message: string;
  latencyMs?: number;
}
