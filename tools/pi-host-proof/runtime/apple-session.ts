import { BACKGROUND_CONTEXT } from '@earendil-works/chord/context';
import { Harness, type HarnessOptions } from '@earendil-works/pi-durable';
import { SqliteStorage } from '@earendil-works/pi-durable/storage/sqlite';
import { NativeDatabase } from './database.ts';

type WakeValue = { active?: boolean; at?: number; [key: string]: unknown };

/** Platform lifetime only. Pi retains all scheduling, checkpoint and recovery decisions. */
export class ApplePiSession {
  options: Omit<HarnessOptions, 'now' | 'onWake' | 'setTimer'>;
  now: () => number;
  publishWake: (wake: WakeValue) => void;
  harness: Harness | undefined;
  tail: Promise<unknown> = Promise.resolve();
  wakeTimer: ReturnType<typeof setTimeout> | undefined;
  acceptingWake = false;

  constructor(
    options: Omit<HarnessOptions, 'now' | 'onWake' | 'setTimer'>,
    {
      now = Date.now,
      publishWake = (wake: WakeValue) => {
        const result = JSON.parse(nativePublishWake(JSON.stringify(wake))) as { ok: boolean; error?: { message: string } };
        if (!result.ok) throw new Error(result.error?.message ?? 'Wake failed');
      },
    }: { now?: () => number; publishWake?: (wake: WakeValue) => void } = {},
  ) {
    this.options = options;
    this.now = now;
    this.publishWake = publishWake;
  }

  transition<T>(operation: () => Promise<T>): Promise<T> {
    const result = this.tail.then(operation);
    this.tail = result.catch(() => {});
    return result;
  }

  wake(wake: WakeValue): void {
    if (!this.acceptingWake) return;
    this.publishWake(wake);
    clearTimeout(this.wakeTimer);
    this.wakeTimer = undefined;
    if (wake.at !== undefined && this.harness) {
      // This timer only delivers Pi's next foreground wake. It owns no task state.
      this.wakeTimer = setTimeout(() => {
        this.wakeTimer = undefined;
        if (this.acceptingWake && this.harness) {
          this.wake(this.harness.wake()); // Re-arm if an early/clamped timer fired.
          this.harness.resume();
        }
      }, Math.min(2147483647, Math.max(0, wake.at - this.now())));
    }
  }

  activate(): Promise<Harness> {
    return this.transition(async () => {
      if (this.harness) return this.harness;
      this.acceptingWake = true;
      let harness: Harness | undefined;
      let storage: SqliteStorage | undefined;
      let database: NativeDatabase | undefined;
      try {
        database = new NativeDatabase();
        storage = await SqliteStorage.open(database);
        harness = await Harness.open(
          storage,
          {
            ...this.options,
            now: this.now,
            onWake: (wake) => this.wake(wake),
            setTimer: (callback, delay, { background }) => {
              if (background) return undefined;
              const id = setTimeout(callback, delay);
              return () => clearTimeout(id);
            },
          },
          BACKGROUND_CONTEXT,
        );
        this.harness = harness;
        this.wake(harness.wake());
        harness.resume();
        return harness;
      } catch (error) {
        this.acceptingWake = false;
        clearTimeout(this.wakeTimer);
        this.harness = undefined;
        if (harness) await harness.close(BACKGROUND_CONTEXT);
        else if (storage) await storage.close(BACKGROUND_CONTEXT);
        else if (database) await database.close();
        throw error;
      }
    });
  }

  deactivate(): Promise<void> {
    return this.transition(async () => {
      const harness = this.harness;
      if (!harness) return;
      this.acceptingWake = false;
      clearTimeout(this.wakeTimer);
      this.wakeTimer = undefined;
      try { this.publishWake(harness.wake()); }
      finally {
        try { await harness.close(BACKGROUND_CONTEXT); }
        finally { this.harness = undefined; }
      }
    });
  }
}
