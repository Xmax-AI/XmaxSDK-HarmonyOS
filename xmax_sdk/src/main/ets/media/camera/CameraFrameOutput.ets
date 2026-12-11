//
//  CameraFrameOutput.ets
//  XmaxSDK
//
//  Author: 翁跃庭 (Yueting Weng)
//  GitHub: https://github.com/Xmax-AI/XmaxSDK-HarmonyOS
//
//  Copyright (c) 2026 XMAX.AI PTE. LTD.
//

import { display } from '@kit.ArkUI';
import { camera } from '@kit.CameraKit';
import xmaxVideoNative, {
  NativeFrameReceiver
} from 'libxmax_video.so';
import {
  XmaxError,
  XmaxErrorCode,
  XmaxErrorListener
} from '../../foundation/errors/XmaxError';
import { XmaxLogger } from '../../foundation/logging/XmaxLogger';
import { BufferVideoFrame } from '../../foundation/media/video/BufferVideoFrame';
import { VideoFormat } from '../../foundation/media/video/VideoFormat';
import { VideoFrame } from '../../foundation/media/video/VideoFrame';
import { VideoFramePlane } from '../../foundation/media/video/VideoFramePlane';
import { VideoPixelFormat } from '../../foundation/media/video/VideoPixelFormat';
import { VideoRotation } from '../../foundation/media/video/VideoRotation';
import { RealtimeCameraRotation } from '../../service/realtime/RealtimeCameraRotation';
import { RealtimeVideoFormat } from '../../service/realtime/RealtimeVideoFormat';

/**
 * Receives resized and oriented camera frames.
 *
 * @param frame The NV12 camera frame resized and rotated for the configured output.
 */
export type CameraFrameListener = (
  frame: VideoFrame
) => void;

/** Manages raw camera frame output. */
export class CameraFrameOutput {

  // Platform output and native receiving resources

  /** The platform camera output bound to the capture session. */
  readonly output: camera.PreviewOutput;

  /** The native camera frame receiver. */
  private readonly receiver: NativeFrameReceiver;

  // Camera position and output format

  /** The track's camera position, absent for non-camera media. */
  private readonly position: camera.CameraPosition;

  /** Whether RTC mirrors this output after pixel rotation. */
  private readonly mirrored: boolean;

  /** The current video dimensions, frame rate, and encoding settings. */
  private videoFormat: RealtimeVideoFormat | null = null;

  /** The camera capture frame rate, in fps. */
  private captureFrameRate: number = 0;

  /** The clockwise video rotation. */
  private rotation: VideoRotation = VideoRotation.ROTATION_0;

  /** The orientation determined from the active camera and display. */
  private automaticRotation: VideoRotation = VideoRotation.ROTATION_0;

  /** The requested correction relative to automatic orientation. */
  private rotationCorrection: RealtimeCameraRotation = RealtimeCameraRotation.ROTATION_0;

  /** Whether the output dimensions come from a model framing ratio. */
  private fixedFraming: boolean = false;

  /** The display orientation associated with the current output dimensions. */
  private isDisplayLandscape: boolean = false;

  // Display observation and resource release state

  /** Whether display orientation observation is installed. */
  private isListeningForDisplayChanges: boolean = false;

  /** Whether the owned resource has been released. */
  private isReleased: boolean = false;

  /**
   * Updates camera output orientation after a display change.
   *
   * @param displayId The changed display identifier.
   */
  private readonly displayChangeListener = (displayId: number): void => {
    this.handleDisplayChange(displayId);
  };

  /** Creates raw camera frame output. */
  private constructor(
    output: camera.PreviewOutput,
    receiver: NativeFrameReceiver,
    position: camera.CameraPosition,
    mirrored: boolean
  ) {
    this.output = output;
    this.receiver = receiver;
    this.position = position;
    this.mirrored = mirrored;
  }

  /**
   * Creates camera output and a native receiver delivering frames and errors.
   *
   * @param manager The platform manager creating camera output.
   * @param profile The camera capture profile.
   * @param position The active camera position.
   * @param listener The handler for resized and oriented NV12 camera frames.
   * @param errorListener The component error handler.
   * @param mirrored Whether RTC mirrors the oriented output.
   *
   * @returns The frame output for camera session binding.
   */
  static create(
    manager: camera.CameraManager,
    profile: camera.Profile,
    position: camera.CameraPosition,
    listener: CameraFrameListener,
    errorListener: XmaxErrorListener = (_error: XmaxError): void => { },
    mirrored: boolean = position === camera.CameraPosition.CAMERA_POSITION_FRONT
  ): CameraFrameOutput {
    const receiver: NativeFrameReceiver = xmaxVideoNative.createFrameReceiver(
      profile.size.width,
      profile.size.height,
      (
        data: ArrayBuffer | undefined,
        width: number,
        height: number,
        timestampUs: number,
        error?: string
      ): void => {
        CameraFrameOutput.handleNativeFrame(
          listener,
          errorListener,
          data,
          width,
          height,
          timestampUs,
          error
        );
      }
    );

    try {
      const output: camera.PreviewOutput = manager.createPreviewOutput(
        profile,
        receiver.getSurfaceId()
      );
      return new CameraFrameOutput(
        output,
        receiver,
        position,
        mirrored
      );
    } catch (error) {
      receiver.release();

      throw error as Error;
    }
  }

  /**
   * Configures camera output, capture rate, and display observation.
   *
   * @param videoFormat The media output or transport format.
   * @param captureFrameRate The capture frame rate, in fps.
   * @param observeDisplayChange Whether output format follows display orientation.
   * @param preserveDimensions Whether to apply exact dimensions instead of the startup display's orientation.
   * @param fixedFraming Whether the configured dimensions are independent of display orientation.
   * @param rotationCorrection The requested correction relative to automatic orientation.
   */
  configure(
    videoFormat: RealtimeVideoFormat,
    captureFrameRate: number,
    observeDisplayChange: boolean = true,
    preserveDimensions: boolean = false,
    fixedFraming: boolean = false,
    rotationCorrection: RealtimeCameraRotation = RealtimeCameraRotation.ROTATION_0
  ): void {
    if (this.isReleased) {
      return;
    }

    if (observeDisplayChange && !this.isListeningForDisplayChanges) {
      display.on(
        'change',
        this.displayChangeListener
      );
      this.isListeningForDisplayChanges = true;
    }

    const currentDisplay: display.Display = display.getDefaultDisplaySync();
    const automaticRotation: VideoRotation = this.rotationForDisplay(currentDisplay.rotation * 90);
    this.configureNative(
      preserveDimensions || fixedFraming ? videoFormat : this.formatForDisplay(
        videoFormat,
        currentDisplay
      ),
      captureFrameRate,
      this.resolveRotation(automaticRotation, rotationCorrection)
    );
    this.automaticRotation = automaticRotation;
    this.rotationCorrection = rotationCorrection;
    this.fixedFraming = fixedFraming;
    this.isDisplayLandscape = this.displayIsLandscape(currentDisplay);
  }

  /** The configured camera output format, or null before configuration. */
  get currentVideoFormat(): RealtimeVideoFormat | null {
    return this.videoFormat;
  }

  /** Updates pixel rotation and swaps output dimensions only when the display changes orientation. */
  updateOrientation(): void {
    const format: RealtimeVideoFormat | null = this.videoFormat;
    if (this.isReleased || format === null) {
      return;
    }

    const currentDisplay: display.Display = display.getDefaultDisplaySync();
    const landscape: boolean = this.displayIsLandscape(currentDisplay);
    const outputFormat: RealtimeVideoFormat = this.fixedFraming || landscape === this.isDisplayLandscape ? format :
      format.resized(
        format.height,
        format.width
      );
    const automaticRotation: VideoRotation = this.rotationForDisplay(currentDisplay.rotation * 90);
    const rotation: VideoRotation = this.resolveRotation(automaticRotation, this.rotationCorrection);
    if (rotation !== this.rotation || outputFormat.width !== format.width || outputFormat.height !== format.height) {
      this.configureNative(
        outputFormat,
        this.captureFrameRate,
        rotation
      );
    }
    this.automaticRotation = automaticRotation;
    this.isDisplayLandscape = landscape;
  }

  /** Updates the pixel rotation while keeping the output format and capture session. */
  setRotation(
    correction: RealtimeCameraRotation
  ): void {
    const format: RealtimeVideoFormat | null = this.videoFormat;
    if (format === null || this.isReleased || correction === this.rotationCorrection) {
      return;
    }
    this.configureNative(format, this.captureFrameRate, this.resolveRotation(this.automaticRotation, correction));
    this.rotationCorrection = correction;
  }

  /** Applies the correction before RTC's horizontal mirroring. */
  private resolveRotation(
    automatic: VideoRotation,
    correction: RealtimeCameraRotation
  ): VideoRotation {
    const correctionDegrees: number = correction;
    const degrees: number = this.mirrored ? -correctionDegrees : correctionDegrees;
    return ((automatic + degrees + 360) % 360) as VideoRotation;
  }

  /**
   * Checks the display's current orientation.
   *
   * @param currentDisplay The display orientation information.
   */
  private displayIsLandscape(
    currentDisplay: display.Display
  ): boolean {
    return currentDisplay.orientation === display.Orientation.LANDSCAPE ||
      currentDisplay.orientation === display.Orientation.LANDSCAPE_INVERTED;
  }

  /**
   * Adjusts output width and height for display orientation.
   *
   * @param format The video format to use.
   * @param currentDisplay The current display orientation information.
   *
   * @returns The video format for current display orientation.
   */
  private formatForDisplay(
    format: RealtimeVideoFormat,
    currentDisplay: display.Display
  ): RealtimeVideoFormat {
    const shortSide: number = Math.min(format.width, format.height);
    const longSide: number = Math.max(format.width, format.height);
    return this.displayIsLandscape(currentDisplay) ?
      format.resized(
        longSide,
        shortSide
      ) :
      format.resized(
        shortSide,
        longSide
      );
  }

  /**
   * Submits dimensions, rotation, and capture rate to the native receiver.
   *
   * @param videoFormat The media output or transport format.
   * @param captureFrameRate The capture frame rate, in fps.
   * @param rotation The rotation to apply to the video image.
   */
  private configureNative(
    videoFormat: RealtimeVideoFormat,
    captureFrameRate: number,
    rotation: VideoRotation
  ): void {
    this.receiver.configure(
      videoFormat.width,
      videoFormat.height,
      rotation,
      videoFormat.fps,
      captureFrameRate
    );

    this.videoFormat = videoFormat;
    this.captureFrameRate = captureFrameRate;
    this.rotation = rotation;
  }

  /**
   * Updates camera output after display rotation.
   *
   * @param displayId The changed display identifier.
   */
  private handleDisplayChange(
    displayId: number
  ): void {
    const videoFormat: RealtimeVideoFormat | null = this.videoFormat;
    if (this.isReleased || videoFormat === null) {
      return;
    }

    try {
      const currentDisplay: display.Display = display.getDefaultDisplaySync();
      if (currentDisplay.id !== displayId) {
        return;
      }

      this.updateOrientation();
    } catch (error) {
      this.logError(
        XmaxLogger.localized(
          "更新相机帧旋转角度",
          "Update Camera Frame Rotation"
        ),
        error
      );
    }
  }

  /** Stops display and frame callbacks and releases camera output and the native receiver. */
  async release(): Promise<void> {
    if (this.isReleased) {
      return;
    }

    this.isReleased = true;
    this.videoFormat = null;

    if (this.isListeningForDisplayChanges) {
      this.isListeningForDisplayChanges = false;
      try {
        display.off(
          'change',
          this.displayChangeListener
        );
      } catch (error) {
        this.logError(
          XmaxLogger.localized(
            "移除相机屏幕变化监听",
            "Remove Camera Display Change Listener"
          ),
          error
        );
      }
    }

    try {
      await this.output.release();
    } catch (error) {
      this.logError(
        XmaxLogger.localized(
          "释放相机视频帧输出",
          "Release Camera Frame Output"
        ),
        error
      );
    }

    try {
      this.receiver.release();
    } catch (error) {
      this.logError(
        XmaxLogger.localized(
          "释放 Native 相机视频帧接收器",
          "Release Native Camera Frame Receiver"
        ),
        error
      );
    }
  }

  /**
   * Validates native output and delivers NV12 frames, reporting processing failures.
   *
   * @param listener The handler for resized and oriented NV12 camera frames.
   * @param errorListener The component error handler.
   * @param data The converted NV12 pixel buffer; undefined is ignored when no error is reported.
   * @param width The frame width, in pixels.
   * @param height The frame height, in pixels.
   * @param timestampUs The media frame timestamp, in microseconds.
   * @param error The native camera processing failure description, when present.
   */
  private static handleNativeFrame(
    listener: CameraFrameListener,
    errorListener: XmaxErrorListener,
    data: ArrayBuffer | undefined,
    width: number,
    height: number,
    timestampUs: number,
    error?: string
  ): void {
    if (error !== undefined) {
      XmaxLogger.error(
        `${XmaxLogger.localized("接收 Native 相机视频帧失败 (Native Camera Frame Receive Failed)\n└─ 原因：", "接收 Native 相机视频帧失败 (Native Camera Frame Receive Failed)\n└─ Reason: ")}${error}`,
        'Camera'
      );

      try {
        errorListener(new XmaxError(
          XmaxErrorCode.MEDIA_ERROR,
          error
        ));
      } catch (listenerError) {
        const reason: string = listenerError instanceof Error ?
          listenerError.message : String(listenerError);
        XmaxLogger.error(
          `${XmaxLogger.localized("相机错误监听器执行失败 (Camera Error Listener Failed)\n└─ 原因：", "相机错误监听器执行失败 (Camera Error Listener Failed)\n└─ Reason: ")}${reason}`,
          'Camera'
        );
      }
      return;
    }

    if (data === undefined || width <= 0 || height <= 0) {
      return;
    }

    const lumaLength: number = width * height;
    const frame: VideoFrame = new BufferVideoFrame(
      new VideoFormat(
        width,
        height,
        VideoPixelFormat.NV12
      ),
      timestampUs,
      [
        new VideoFramePlane(
          data,
          width,
          0,
          lumaLength
        ),
        new VideoFramePlane(
          data,
          width,
          lumaLength,
          lumaLength / 2
        )
      ]
    );

    try {
      listener(frame);
    } catch (frameError) {
      const reason: string = frameError instanceof Error ?
        frameError.message : String(frameError);
      XmaxLogger.error(
        `${XmaxLogger.localized("处理 Native 相机视频帧失败 (Native Camera Frame Processing Failed)\n└─ 原因：", "处理 Native 相机视频帧失败 (Native Camera Frame Processing Failed)\n└─ Reason: ")}${reason}`,
        'Camera'
      );
    }
  }

  /**
   * Resolves frame rotation from display orientation and camera position.
   *
   * @param displayRotation The system display rotation value.
   *
   * @returns The rotation for native frame conversion.
   */
  private rotationForDisplay(
    displayRotation: number
  ): VideoRotation {
    let rotation: number = this.output.getPreviewRotation(
      displayRotation
    );
    // Raw front-camera landscape frames need 180-degree compensation before RTC horizontal mirroring.
    if (this.position === camera.CameraPosition.CAMERA_POSITION_FRONT &&
      (displayRotation === 90 || displayRotation === 270)) {
      rotation = (rotation + 180) % 360;
    }

    switch (rotation) {
      case camera.ImageRotation.ROTATION_90:
        return VideoRotation.ROTATION_90;
      case camera.ImageRotation.ROTATION_180:
        return VideoRotation.ROTATION_180;
      case camera.ImageRotation.ROTATION_270:
        return VideoRotation.ROTATION_270;
      default:
        return VideoRotation.ROTATION_0;
    }
  }

  /**
   * Logs camera frame output failures.
   *
   * @param action The resource operation name or function.
   * @param error The exception raised while managing camera frame output.
   */
  private logError(
    action: string,
    error: Object
  ): void {
    const errorMessage: string = error instanceof Error ? error.message : String(error);
    const reason: string = errorMessage.length > 0 && errorMessage !== 'undefined' ?
      errorMessage : XmaxLogger.localized(
        "未知错误",
        "Unknown Error"
      );
    XmaxLogger.error(
      `${action}${XmaxLogger.localized("失败\n└─ 原因：", " Failed\n└─ Reason: ")}${reason}`,
      'Camera'
    );
  }
}
