//
//  XmaxRealtimeGenerationManager.ets
//  XmaxSDK
//
//  Author: 翁跃庭 (Yueting Weng)
//  GitHub: https://github.com/Xmax-AI/XmaxSDK-HarmonyOS
//
//  Copyright (c) 2026 XMAX.AI PTE. LTD.
//

import { ImageSize } from '../../service/media/ImageSize';
import { MediaService } from '../../service/media/MediaService';
import { MediaServicing } from '../../service/media/MediaServicing';
import { util } from '@kit.ArkTS';
import { RUNTIME_PLATFORM } from '../../foundation/runtime/RuntimeInfo';
import { XmaxLogger } from '../../foundation/logging/XmaxLogger';
import {
  XmaxError,
  XmaxErrorCode
} from '../../foundation/errors/XmaxError';
import { MediaControlling } from '../../media/MediaControlling';
import { RealtimeContext } from '../../service/realtime/RealtimeContext';
import { RealtimeGenerationParameters } from '../../service/realtime/RealtimeGenerationOptions';
import { RealtimeStartup } from '../../service/realtime/RealtimeStartup';
import { RealtimeTimingStage } from '../../service/realtime/RealtimeTiming';
import { RealtimeVideoFormat } from '../../service/realtime/RealtimeVideoFormat';
import { StreamControlling } from '../../stream/StreamControlling';

/** Verifies generation operation validity, throwing cancellation if invalidated. */
type GenerationValidity = () => void;

/** The result waits owned by a realtime lifecycle operation. */
interface GenerationReadiness {
  readonly waitForConfirmation: (confirmation: Promise<void>) => Promise<void>;
  readonly waitForFirstFrame: () => Promise<void>;
  readonly startup?: RealtimeStartup;
}

const TASK_ID_PREFIX: string = 'task-';

/** Coordinates generation signaling, result confirmation, condition updates, and interactions. */
export class XmaxRealtimeGenerationManager {

  // Media and stream dependencies

  /** The controller owning local media and its RTC engine lifecycle. */
  private readonly mediaController: MediaControlling;

  /** The controller coordinating RTC rooms, streams, and signaling. */
  private readonly streamController: StreamControlling;

  /** The service resolving model-specific media dimensions. */
  private readonly mediaService: MediaServicing;

  // Committed and pending generation conditions

  /** The conditions cached from the active generation task. */
  private currentContext: RealtimeContext | null = null;

  /** The latest conditions pending generation confirmation. */
  private startingContext: RealtimeContext | null = null;

  /** The in-flight condition update that format changes must follow. */
  private conditionSubmission: Promise<void> | undefined = undefined;

  /** Static generation configuration is cached internally, outside the public RealtimeContext. */
  private currentExtraParams?: RealtimeGenerationParameters;

  /** The static-image parameters pending generation confirmation. */
  private startingExtraParams?: RealtimeGenerationParameters;

  // Pending video format

  /** The media format awaiting generation confirmation. */
  private startingVideoFormat: RealtimeVideoFormat | null = null;

  // Committed and pending face restoration settings

  /** The face restoration setting of the active task. */
  private currentFaceRestoration: boolean = false;

  /** The face restoration setting pending generation confirmation. */
  private startingFaceRestoration: boolean | null = null;

  /** Creates a generation manager. */
  constructor(
    mediaController: MediaControlling,
    streamController: StreamControlling,
    mediaService: MediaServicing = new MediaService()
  ) {
    // Business components
    this.mediaController = mediaController;
    this.streamController = streamController;
    this.mediaService = mediaService;
  }

  /**
   * Validates initial generation conditions before starting or changing resources.
   *
   * @param context The prompt, reference image, and face detection configuration.
   */
  validateContext(
    context?: RealtimeContext,
    extraParams?: RealtimeGenerationParameters
  ): void {
    const resolved: RealtimeGenerationParameters | undefined =
      context === undefined ? this.currentExtraParams : extraParams;
    if (resolved?.static_generate && !resolved.static_image_path) {
      throw new XmaxError(
        XmaxErrorCode.INVALID_CONFIGURATION,
        'Static generation requires a non-empty static_image_path'
      );
    }

    if (context === undefined && this.currentContext === null) {
      throw new XmaxError(
        XmaxErrorCode.INVALID_CONFIGURATION,
        'A realtime context is required for the first generation'
      );
    }
  }

  /**
   * Starts generation and waits for the task's matching result stream.
   *
   * @param videoFormat The current local media format.
   * @param context The generation conditions, required for the first request.
   * @param ensureCurrent The callback verifying generation operation validity.
   * @param readiness The lifecycle operation's cancellable result waits.
   * @param faceRestoration Whether to restore the original face; internal restarts may retain it,
   * while public calls default to false.
   * @param targetSize The optional result stream target dimensions.
   *
   * @returns The confirmed generation task identifier.
   */
  async start(
    videoFormat: RealtimeVideoFormat,
    context: RealtimeContext | undefined,
    ensureCurrent: GenerationValidity,
    readiness?: GenerationReadiness,
    faceRestoration?: boolean,
    targetSize?: ImageSize,
    extraParams?: RealtimeGenerationParameters
  ): Promise<string> {
    this.validateContext(
      context,
      extraParams
    );

    const resolvedContext: RealtimeContext | null = context ?? this.currentContext;
    if (resolvedContext === null) {
      throw new XmaxError(
        XmaxErrorCode.INVALID_CONFIGURATION,
        'A realtime context is required for the first generation'
      );
    }

    const taskId: string = XmaxRealtimeGenerationManager.createTaskId();
    this.startingContext = resolvedContext;
    this.startingExtraParams = context === undefined ? this.currentExtraParams : extraParams;
    this.startingVideoFormat = videoFormat;
    this.startingFaceRestoration = faceRestoration ?? this.currentFaceRestoration;

    try {
      const confirmation: Promise<void> = this.streamController.beginGeneration(
        taskId,
        this.generationFormat(videoFormat),
        resolvedContext,
        this.startingFaceRestoration,
        targetSize ?? this.targetSize(videoFormat),
        this.mediaController.usesContainPadding,
        this.startingExtraParams,
        readiness?.startup,
        ensureCurrent
      );
      await (readiness === undefined ? confirmation : readiness.waitForConfirmation(confirmation));
      ensureCurrent();

      const confirmationOnly: boolean = this.startingExtraParams?.static_generate === true;
      if (confirmationOnly) {
        readiness?.startup?.confirmReady(true);
      } else {
        readiness?.startup?.recordStage(RealtimeTimingStage.FIRST_FRAME);
      }

      this.mediaController.start(
        taskId,
        this.startingVideoFormat ?? videoFormat
      );

      if (!confirmationOnly && readiness !== undefined) {
        await readiness.waitForFirstFrame();
        ensureCurrent();
        readiness.startup?.confirmReady();
      }

      // Cache conditions only after the result is ready.
      this.currentContext = this.startingContext ?? resolvedContext;
      this.currentExtraParams = this.startingExtraParams;
      this.currentFaceRestoration = this.startingFaceRestoration ?? this.currentFaceRestoration;
      return taskId;
    } catch (error) {
      // An owning lifecycle operation handles task cleanup and any stop signal failure.
      if (readiness === undefined) {
        try {
          this.stop(taskId);
        } catch (cleanupError) {
          XmaxLogger.error(
            `${XmaxLogger.localized("取消生成等待失败 (Failed to Cancel Generation Wait)\n└─ 原因：", "取消生成等待失败 (Failed to Cancel Generation Wait)\n└─ Reason: ")}${XmaxError.from(cleanupError).message}`,
            'Realtime'
          );
        }
      }

      throw XmaxError.from(error);
    } finally {
      this.startingContext = null;
      this.startingExtraParams = undefined;
      this.startingVideoFormat = null;
      this.startingFaceRestoration = null;
    }
  }

  /**
   * Synchronizes a pending media format and updates the interaction coordinate baseline.
   *
   * @param format The current processed local media format.
   */
  async updateVideoFormat(
    format: RealtimeVideoFormat
  ): Promise<void> {
    const taskId: string = this.streamController.currentGenerationTaskId;
    while (taskId.length > 0 && this.streamController.currentGenerationTaskId === taskId &&
      this.conditionSubmission !== undefined) {
      // Reuse the latest committed conditions after an overlapping user request settles.
      await this.conditionSubmission.catch((): void => {});
    }
    const context: RealtimeContext | null = this.startingContext ?? this.currentContext;
    if (taskId.length === 0 || this.streamController.currentGenerationTaskId !== taskId || context === null) {
      return;
    }

    await this.streamController.updateGeneration(
      taskId,
      this.generationFormat(format),
      context,
      this.startingFaceRestoration ?? this.currentFaceRestoration,
      undefined,
      this.mediaController.usesContainPadding,
      this.startingContext !== null ? this.startingExtraParams : this.currentExtraParams
    );

    if (this.streamController.currentGenerationTaskId !== taskId) {
      return;
    }
    if (this.startingContext !== null) {
      this.startingVideoFormat = format;
    } else {
      this.mediaController.start(
        taskId,
        format
      );
    }
  }

  /**
   * Updates active interaction bindings and optional generation conditions.
   *
   * @param taskId The current generation task identifier.
   * @param videoFormat The current local media format.
   * @param context The new conditions, or undefined to reuse cached conditions.
   * @param faceRestoration The optional face restoration setting; omitting it and context only
   * restores interaction bindings.
   * @param extraParams The optional static generation parameters.
   * @param ensureCurrent Checks operation ownership before submitting or caching conditions.
   * @param startup The public request supplying the condition update deadline.
   */
  async update(
    taskId: string,
    videoFormat: RealtimeVideoFormat,
    context?: RealtimeContext,
    faceRestoration?: boolean,
    extraParams?: RealtimeGenerationParameters,
    ensureCurrent?: GenerationValidity,
    startup?: RealtimeStartup
  ): Promise<void> {
    ensureCurrent?.();
    if (context === undefined && faceRestoration === undefined) {
      this.mediaController.start(taskId, videoFormat);
      return;
    }

    const resolvedContext: RealtimeContext | null = context ?? this.startingContext ?? this.currentContext;
    if (resolvedContext === null) {
      throw new XmaxError(
        XmaxErrorCode.INVALID_CONFIGURATION,
        'A realtime context is required for the first generation'
      );
    }

    const resolvedFaceRestoration: boolean =
      faceRestoration ?? this.startingFaceRestoration ?? this.currentFaceRestoration;
    const resolvedExtraParams: RealtimeGenerationParameters | undefined = context !== undefined ? extraParams :
      this.startingContext !== null ? this.startingExtraParams : this.currentExtraParams;

    const submission: Promise<void> = this.streamController.updateGeneration(
      taskId,
      this.generationFormat(videoFormat),
      resolvedContext,
      resolvedFaceRestoration,
      undefined,
      this.mediaController.usesContainPadding,
      resolvedExtraParams,
      ensureCurrent,
      startup
    );
    this.conditionSubmission = submission;

    try {
      await submission;
      ensureCurrent?.();
      if (this.streamController.currentGenerationTaskId !== taskId) {
        throw new XmaxError(XmaxErrorCode.CANCELLED, 'Generation task is no longer active');
      }
      this.mediaController.start(taskId, videoFormat);
      // Cache conditions after successful submission so a later update can reuse them.
      if (this.startingContext !== null) {
        this.startingContext = resolvedContext;
        this.startingExtraParams = resolvedExtraParams;
        this.startingFaceRestoration = resolvedFaceRestoration;
      } else {
        this.currentContext = resolvedContext;
        this.currentExtraParams = resolvedExtraParams;
        this.currentFaceRestoration = resolvedFaceRestoration;
      }
    } finally {
      if (this.conditionSubmission === submission) {
        this.conditionSubmission = undefined;
      }
    }
  }

  /**
   * Resolves canvas format from model rules while preserving frame rate and encoder settings.
   *
   * @param format The current processed local media format.
   *
   * @returns The video format satisfying canvas constraints.
   */
  private generationFormat(
    format: RealtimeVideoFormat
  ): RealtimeVideoFormat {
    const size: ImageSize = this.mediaService.resolveGenerationSize(new ImageSize(
      format.width,
      format.height
    ));
    return size.width === format.width && size.height === format.height ? format :
      format.resized(
        size.width,
        size.height
      );
  }

  /**
   * Resolves result dimensions for media aspect ratio and model constraints.
   *
   * @param format The current processed local media format.
   *
   * @returns The requested result stream dimensions.
   */
  private targetSize(
    format: RealtimeVideoFormat
  ): ImageSize {
    const size: ImageSize = new ImageSize(
      format.width,
      format.height
    );
    // A fallback for independent internal use; the realtime manager passes quality-adjusted dimensions explicitly.
    return this.mediaService.resolveTargetSize(
      size,
      size
    );
  }

  /**
   * Stops a task, its interactions, and result-stream wait.
   *
   * @param taskId The generation task to stop.
   * @param throwOnSendFailure Whether to propagate a stop signal failure.
   */
  stop(
    taskId: string,
    throwOnSendFailure: boolean = false
  ): void {
    if (taskId.length > 0 && this.streamController.currentGenerationTaskId !== taskId) {
      return;
    }

    this.mediaController.stop();

    this.streamController.stopGeneration(taskId, throwOnSendFailure);
  }

  /**
   * Clears cached conditions and stops the current generation task.
   *
   * @param taskId The optional task identifier; omission stops the current pending task.
   */
  reset(
    taskId: string = ''
  ): void {
    this.currentContext = null;
    this.currentExtraParams = undefined;
    this.currentFaceRestoration = false;

    this.stop(taskId);
  }

  /**
   * Creates a task identifier linking generation signals and results.
   *
   * @returns The unique generation task identifier.
   */
  private static createTaskId(): string {
    const uuid: string = util.generateRandomUUID(true).replace(
      /-/g,
      ''
    );

    const bytes: Uint8Array = new Uint8Array(16);
    for (let index: number = 0; index < bytes.length; index++) {
      bytes[index] = Number.parseInt(
        uuid.substring(
          index * 2,
          index * 2 + 2
        ),
        16
      );
    }

    const encoded: string = new util.Base64Helper().encodeToStringSync(bytes)
      .replace(
        /\+/g,
        '-'
      ).replace(
        /\//g,
        '_'
      ).replace(
        /=/g,
        ''
      );
    return `${TASK_ID_PREFIX}${encoded}?os=${RUNTIME_PLATFORM}`;
  }

}
