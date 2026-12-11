//
//  RealtimeModel.ets
//  XmaxSDK
//
//  Author: 翁跃庭 (Yueting Weng)
//  GitHub: https://github.com/Xmax-AI/XmaxSDK-HarmonyOS
//
//  Copyright (c) 2026 XMAX.AI PTE. LTD.
//

import { XmaxError, XmaxErrorCode } from '../../foundation/errors/XmaxError';
import { RealtimeVideoFormat } from './RealtimeVideoFormat';
import { RealtimeCameraRatio } from './RealtimeCameraRatio';
import { ImageSize } from '../media/ImageSize';

/** A realtime generation model supported by XmaxSDK. */
export enum RealtimeModel {

  /**
   * The X2.0 model.
   *
   * @deprecated Use `RealtimeModel.X2_2` for new integrations.
   */
  X2_0 = 'x2.0',

  /**
   * The X2.1 model.
   *
   * @deprecated Use `RealtimeModel.X2_2` for new integrations.
   */
  X2_1 = 'x2.1',

  /**
   * The X2.1 Flash model.
   *
   * @deprecated Use `RealtimeModel.X2_2_FLASH` for new integrations.
   */
  X2_1_FLASH = 'x2.1-flash',

  /** The X2.2 model. */
  X2_2 = 'x2.2',

  /** The X2.2 Flash model. */
  X2_2_FLASH = 'x2.2-flash'
}

/** A built-in realtime model's input constraints and default media format. */
export class ModelDefinition {

  /** The model name sent to the server. */
  readonly name: RealtimeModel;

  /** The model's display name. */
  get displayName(): string {
    switch (this.name) {
      case RealtimeModel.X2_0:
        return 'X2.0';
      case RealtimeModel.X2_1:
        return 'X2.1';
      case RealtimeModel.X2_1_FLASH:
        return 'X2.1-Flash';
      case RealtimeModel.X2_2:
        return 'X2.2';
      case RealtimeModel.X2_2_FLASH:
        return 'X2.2-Flash';
    }
  }

  /**
   * The fixed generation canvas dimensions, or an empty array for pixel-area constraints. Camera
   * requests must match a bucket exactly; images and videos retain their aspect ratio.
   */
  get resolutionBuckets(): ImageSize[] {
    return Array.from(this.cameraSizes().values());
  }

  /** Resolves a camera framing ratio to the model's output dimensions. */
  resolveCameraFormat(ratio: RealtimeCameraRatio): RealtimeVideoFormat {
    const size: ImageSize | undefined = this.cameraSizes().get(ratio);
    if (size === undefined) {
      throw new XmaxError(
        XmaxErrorCode.INVALID_CONFIGURATION,
        `Model ${this.name} does not support camera ratio ${ratio}`
      );
    }
    return new RealtimeVideoFormat(size.width, size.height, this.defaultFrameRate);
  }

  private cameraSizes(): Map<RealtimeCameraRatio, ImageSize> {
    switch (this.name) {
      case RealtimeModel.X2_0:
        return new Map<RealtimeCameraRatio, ImageSize>();
      case RealtimeModel.X2_1:
      case RealtimeModel.X2_2:
        return new Map<RealtimeCameraRatio, ImageSize>([
          [RealtimeCameraRatio.RATIO_16_9, new ImageSize(1920, 1080)],
          [RealtimeCameraRatio.RATIO_9_16, new ImageSize(1080, 1920)],
          [RealtimeCameraRatio.RATIO_1_1, new ImageSize(1408, 1408)],
          [RealtimeCameraRatio.RATIO_3_4, new ImageSize(1152, 1536)],
          [RealtimeCameraRatio.RATIO_4_3, new ImageSize(1536, 1152)]
        ]);
      case RealtimeModel.X2_1_FLASH:
      case RealtimeModel.X2_2_FLASH:
        return new Map<RealtimeCameraRatio, ImageSize>([
          [RealtimeCameraRatio.RATIO_9_16, new ImageSize(704, 1280)],
          [RealtimeCameraRatio.RATIO_16_9, new ImageSize(1280, 704)],
          [RealtimeCameraRatio.RATIO_1_1, new ImageSize(960, 960)],
          [RealtimeCameraRatio.RATIO_4_3, new ImageSize(1024, 768)],
          [RealtimeCameraRatio.RATIO_3_4, new ImageSize(768, 1024)]
        ]);
    }
  }

  /** The minimum uplink or variable generation canvas area, in pixels. */
  get minimumInputPixels(): number {
    return this.name === RealtimeModel.X2_0 ? 600000 : 200000;
  }

  /** The maximum local media area, in pixels, also limiting variable generation canvases. */
  get maximumInputPixels(): number {
    switch (this.name) {
      case RealtimeModel.X2_0:
        return 1280000;
      case RealtimeModel.X2_1:
      case RealtimeModel.X2_2:
        return 2100000;
      case RealtimeModel.X2_1_FLASH:
      case RealtimeModel.X2_2_FLASH:
        return 960 * 960;
    }
  }

  /**
   * The variable generation canvas dimension alignment, in pixels. Local media dimensions are
   * aligned to 4.
   */
  get inputSizeAlignment(): number {
    return 32;
  }

  /** The frame rate used when no video format is specified, in fps. */
  get defaultFrameRate(): number {
    return 30;
  }

  /** The default portrait camera capture format. */
  get defaultCameraVideoFormat(): RealtimeVideoFormat {
    const portrait: ImageSize | undefined = this.resolutionBuckets.find((size: ImageSize): boolean =>
      size.width < size.height);
    return new RealtimeVideoFormat(
      portrait?.width ?? 832,
      portrait?.height ?? 1472,
      this.defaultFrameRate
    );
  }

  /**
   * Creates a model definition.
   *
   * @param name The model name recognized by the server.
   */
  constructor(
    name: RealtimeModel
  ) {
    if (!Object.values(RealtimeModel).includes(name)) {
      throw new XmaxError(
        XmaxErrorCode.INVALID_CONFIGURATION,
        `Unsupported realtime model: ${name}`
      );
    }
    this.name = name;
  }
}

/** A factory for realtime model definitions. */
export class RealtimeModels {

  /**
   * Creates a definition for an SDK model.
   *
   * @param model The supported realtime model.
   *
   * @returns The model definition for RealtimeConfiguration.
   */
  static realtime(
    model: RealtimeModel
  ): ModelDefinition {
    return new ModelDefinition(model);
  }
}
