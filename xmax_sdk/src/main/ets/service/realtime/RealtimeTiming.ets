//
//  RealtimeTiming.ets
//  XmaxSDK
//
//  Author: 翁跃庭 (Yueting Weng)
//  GitHub: https://github.com/Xmax-AI/XmaxSDK-HarmonyOS
//
//  Copyright (c) 2026 XMAX.AI PTE. LTD.
//

import systemDateTime from '@ohos.systemDateTime';
import { ErrorMessageFormatter } from '../../foundation/errors/ErrorMessageFormatter';
import { XmaxError, XmaxErrorCode } from '../../foundation/errors/XmaxError';
import { XmaxLogger } from '../../foundation/logging/XmaxLogger';
import { XmaxLoggerOption } from '../../foundation/logging/XmaxLoggerOption';

/** Returns the monotonic uptime in milliseconds for realtime performance measurements. */
export function realtimeUptimeMilliseconds(): number {
  try {
    return systemDateTime.getUptime(systemDateTime.TimeType.ACTIVE, true) / 1000000;
  } catch (_error) {
    return Number.NaN;
  }
}

/** Formats the elapsed time for a signaling transport log. */
export function realtimeElapsedDescription(
  startedAt: number
): string {
  const elapsed: number = realtimeUptimeMilliseconds() - startedAt;
  return Number.isFinite(elapsed) ? `${Math.floor(Math.max(0, elapsed))} ms` : 'unavailable';
}

/** A clock supplying monotonic milliseconds. */
type TimingClock = () => number;

/** The stages recorded for a generation start. */
export enum RealtimeTimingStage {
  PREVIOUS_CLEANUP,
  SESSION_CREATION,
  RTC_INITIALIZATION,
  LOCAL_STREAM_PREPARATION,
  ROOM_JOIN,
  PUBLICATION,
  START_SIGNAL_SUBMISSION,
  REMOTE_STREAM_WAIT,
  FIRST_FRAME
}

/** Localized stage labels and the action used in timeout errors. */
interface StageDescription {
  chinese: string;
  english: string;
  action: string;
}

/** Creates independent startup timelines with a shared monotonic clock. */
export class RealtimeTiming {
  private readonly clock: TimingClock;

  constructor(
    clock: TimingClock = realtimeUptimeMilliseconds
  ) {
    this.clock = clock;
  }

  makeAttempt(): RealtimeTimingAttempt {
    return new RealtimeTimingAttempt(this.clock);
  }
}

/** Collects startup phases in first-visit order and sums repeated phases. */
export class RealtimeTimingAttempt {
  private readonly clock: TimingClock;
  private readonly startedAt: number;
  private readonly durations: Map<RealtimeTimingStage, number> = new Map();
  private activeStage?: RealtimeTimingStage;
  private stageStartedAt: number;
  private stoppedAt?: number;
  private isConditionUpdate: boolean = false;
  private confirmationOnly: boolean = false;
  private reported: boolean = false;
  private clockAvailable: boolean = true;

  constructor(
    clock: TimingClock
  ) {
    this.clock = clock;
    this.startedAt = this.now();
    this.stageStartedAt = this.startedAt;
  }

  get elapsedMilliseconds(): number | undefined {
    const now: number = this.now();
    return this.clockAvailable ? Math.max(0, now - this.startedAt) : undefined;
  }

  /** Ends the previous stage and starts the next one, if supplied. */
  recordStage(
    stage?: RealtimeTimingStage
  ): void {
    if (this.stoppedAt !== undefined || this.isConditionUpdate || this.activeStage === stage) {
      return;
    }

    const now: number = this.now();
    this.accumulate(now);
    this.activeStage = stage;
    this.stageStartedAt = now;
  }

  /** Applies the request deadline to a condition update without emitting a startup summary. */
  markConditionUpdate(): void {
    if (this.stoppedAt === undefined) {
      this.isConditionUpdate = true;
    }
  }

  /** Freezes the timeline when the result becomes usable. */
  stop(
    confirmationOnly: boolean
  ): void {
    this.confirmationOnly = confirmationOnly;
    this.freeze();
  }

  /** Freezes the pending phase before rollback can change it. */
  timeout(): XmaxError {
    if (this.isConditionUpdate) {
      return new XmaxError(
        XmaxErrorCode.TIMEOUT,
        'Realtime generation timed out while updating the generation conditions.'
      );
    }

    const stage: RealtimeTimingStage = this.activeStage ?? RealtimeTimingStage.LOCAL_STREAM_PREPARATION;
    if (this.stoppedAt === undefined && this.activeStage === undefined) {
      this.activeStage = stage;
    }
    this.freeze();
    return new XmaxError(
      XmaxErrorCode.TIMEOUT,
      `Realtime generation startup timed out while ${RealtimeTimingAttempt.describe(stage).action}.`
    );
  }

  /** Reports one localized performance summary for a start that completed or failed. */
  report(
    error?: XmaxError
  ): void {
    if (this.reported || this.isConditionUpdate) {
      return;
    }
    this.reported = true;
    const finishedAt: number = this.freeze();
    if (!this.clockAvailable || error?.code === XmaxErrorCode.CANCELLED) {
      return;
    }

    try {
      XmaxLogger.info((): string => this.format(finishedAt, error), 'Timing', XmaxLoggerOption.PERFORMANCE);
    } catch (_error) {
      // Timing logs must not change the generation result.
    }
  }

  /** Finalizes the active stage once. */
  private freeze(): number {
    if (this.stoppedAt === undefined) {
      this.stoppedAt = this.now();
      this.accumulate(this.stoppedAt);
    }
    return this.stoppedAt;
  }

  /** Keeps a platform clock failure out of the generation lifecycle. */
  private now(): number {
    try {
      const value: number = this.clock();
      if (Number.isFinite(value) && value >= 0) {
        return value;
      }
    } catch (_error) {
      // The deadline has a fallback clock for this case.
    }
    this.clockAvailable = false;
    return 0;
  }

  private accumulate(
    now: number
  ): void {
    const stage: RealtimeTimingStage | undefined = this.activeStage;
    if (stage !== undefined) {
      const elapsed: number = Math.max(0, now - this.stageStartedAt);
      this.durations.set(stage, (this.durations.get(stage) ?? 0) + elapsed);
    }
  }

  private format(
    finishedAt: number,
    error?: XmaxError
  ): string {
    const title: string = error !== undefined ?
      XmaxLogger.localized('实时生成启动未完成耗时', 'Incomplete Realtime Generation Startup Timing') :
      this.confirmationOnly ? XmaxLogger.localized('静态生成任务确认耗时', 'Static Generation Confirmation Timing') :
        XmaxLogger.localized('实时生成启动耗时', 'Realtime Generation Startup Timing');
    const separator: string = XmaxLogger.localized('：', ': ');
    const total: string = error === undefined ? XmaxLogger.localized('总耗时', 'Total') :
      XmaxLogger.localized('已耗时', 'Elapsed');
    const details: string[] = [total + separator + Math.max(0, finishedAt - this.startedAt).toFixed(1) + ' ms'];

    if (error !== undefined && this.activeStage !== undefined) {
      details.push(XmaxLogger.localized('停留阶段', 'Pending Stage') + separator + this.label(this.activeStage));
    }
    this.durations.forEach((elapsed: number, stage: RealtimeTimingStage): void => {
      details.push(this.label(stage) + separator + elapsed.toFixed(1) + ' ms');
    });
    if (error !== undefined) {
      const reason: string = error.code === XmaxErrorCode.TIMEOUT ? error.message : ErrorMessageFormatter.format(error);
      details.push(XmaxLogger.localized('失败原因', 'Failure Reason') + separator + reason);
    }

    return [title, ...details.map((detail: string, index: number): string =>
      (index === details.length - 1 ? '└─ ' : '├─ ') + detail)].join('\n');
  }

  private label(
    stage: RealtimeTimingStage
  ): string {
    const description: StageDescription = RealtimeTimingAttempt.describe(stage);
    return XmaxLogger.localized(description.chinese, description.english);
  }

  private static describe(
    stage: RealtimeTimingStage
  ): StageDescription {
    switch (stage) {
      case RealtimeTimingStage.PREVIOUS_CLEANUP:
        return {
          chinese: '等待上一轮清理', english: 'Previous Request Cleanup',
          action: 'waiting for the previous request to finish cleanup'
        };
      case RealtimeTimingStage.SESSION_CREATION:
        return { chinese: '创建会话', english: 'Session Creation', action: 'creating the session' };
      case RealtimeTimingStage.RTC_INITIALIZATION:
        return { chinese: '初始化 RTC', english: 'RTC Initialization', action: 'initializing RTC' };
      case RealtimeTimingStage.LOCAL_STREAM_PREPARATION:
        return { chinese: '准备本地流', english: 'Local Stream Preparation', action: 'preparing the local stream' };
      case RealtimeTimingStage.ROOM_JOIN:
        return { chinese: 'RTC 入房', english: 'RTC Room Join', action: 'joining the RTC room' };
      case RealtimeTimingStage.PUBLICATION:
        return { chinese: '发布本地流', english: 'Local Stream Publication', action: 'publishing the local stream' };
      case RealtimeTimingStage.START_SIGNAL_SUBMISSION:
        return { chinese: '提交开始信令', english: 'Start Signal Submission', action: 'submitting the start command' };
      case RealtimeTimingStage.REMOTE_STREAM_WAIT:
        return { chinese: '等待远端流', english: 'Remote Stream Wait', action: 'waiting for the remote stream' };
      case RealtimeTimingStage.FIRST_FRAME:
        return { chinese: '等待首帧', english: 'First Frame Wait', action: 'waiting for the first frame' };
    }
  }
}
