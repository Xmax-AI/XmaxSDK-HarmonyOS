//
//  RealtimeStartup.ets
//  XmaxSDK
//
//  Author: 翁跃庭 (Yueting Weng)
//  GitHub: https://github.com/Xmax-AI/XmaxSDK-HarmonyOS
//
//  Copyright (c) 2026 XMAX.AI PTE. LTD.
//

import { XmaxError } from '../../foundation/errors/XmaxError';
import { RealtimeTiming, RealtimeTimingAttempt, RealtimeTimingStage } from './RealtimeTiming';

/** The deadline and timeline for one generation request, including cleanup of its predecessor. */
export class RealtimeStartup {
  private static readonly TIMEOUT_MS: number = 30000;

  private readonly attempt: RealtimeTimingAttempt;
  private readonly fallbackStartedAt: number = Date.now();
  private timer: number = -1;
  private armed: boolean = true;
  private failure?: XmaxError;

  constructor(
    timing: RealtimeTiming = new RealtimeTiming()
  ) {
    this.attempt = timing.makeAttempt();
  }

  /** The remaining time available to an HTTP request while this deadline is armed. */
  get requestTimeoutMs(): number | undefined {
    return this.armed ? Math.max(1, Math.ceil(this.remainingMilliseconds)) : undefined;
  }

  private get remainingMilliseconds(): number {
    const elapsed: number = this.attempt.elapsedMilliseconds ?? Math.max(0, Date.now() - this.fallbackStartedAt);
    return Math.max(0, RealtimeStartup.TIMEOUT_MS - elapsed);
  }

  recordStage(
    stage?: RealtimeTimingStage
  ): void {
    this.attempt.recordStage(stage);
  }

  markConditionUpdate(): void {
    this.attempt.markConditionUpdate();
  }

  /** Freezes the timeline at the first usable frame, or at acknowledgement for a static task. */
  confirmReady(
    confirmationOnly: boolean = false
  ): void {
    if (this.failure !== undefined) {
      throw this.failure;
    }
    this.attempt.stop(confirmationOnly);
    this.disarm();
  }

  /** Limits the public wait while the lifecycle manager retains ownership of cleanup. */
  wait<T>(
    run: () => Promise<T>,
    onTimeout: (error: XmaxError) => void
  ): Promise<T> {
    return new Promise<T>((resolve: (value: T) => void, reject: (error: XmaxError) => void): void => {
      if (this.armed) {
        this.timer = setTimeout((): void => {
          const failure: XmaxError | undefined = this.expire();
          if (failure !== undefined) {
            onTimeout(failure);
            reject(failure);
          }
        }, Math.ceil(this.remainingMilliseconds));
      }
      try {
        run().then(
          (value: T): void => {
            this.disarm();
            resolve(value);
          },
          (error: Object): void => {
            this.disarm();
            reject(XmaxError.from(error));
          }
        );
      } catch (error) {
        this.disarm();
        reject(XmaxError.from(error));
      }
    });
  }

  /** Claims a timeout and freezes the stage before the caller requests rollback. */
  private expire(): XmaxError | undefined {
    if (!this.armed) {
      return undefined;
    }
    this.disarm();
    this.failure = this.attempt.timeout();
    return this.failure;
  }

  /** Ends the deadline after readiness, ordinary completion, or cancellation. */
  disarm(): void {
    this.armed = false;
    if (this.timer >= 0) {
      clearTimeout(this.timer);
      this.timer = -1;
    }
  }

  report(
    error?: XmaxError
  ): void {
    this.attempt.report(error);
  }
}
