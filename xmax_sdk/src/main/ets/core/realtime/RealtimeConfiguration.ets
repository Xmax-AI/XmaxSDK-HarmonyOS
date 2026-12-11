//
//  RealtimeConfiguration.ets
//  XmaxSDK
//
//  Author: 翁跃庭 (Yueting Weng)
//  GitHub: https://github.com/Xmax-AI/XmaxSDK-HarmonyOS
//
//  Copyright (c) 2026 XMAX.AI PTE. LTD.
//

import { XmaxError, XmaxErrorCode } from '../../foundation/errors/XmaxError';
import { RealtimeModel } from '../../service/realtime/RealtimeModel';

const modelIdsByConfiguration: WeakMap<RealtimeConfiguration, string> = new WeakMap<RealtimeConfiguration, string>();

/** The model and adaptive quality settings for a realtime manager. */
export class RealtimeConfiguration {

  /** The built-in model whose media settings are used locally. */
  readonly model: RealtimeModel;

  /**
   * Whether uplink and downlink quality adapt automatically; defaults to true.
   * Disabled connections start at L1 without quality history. Manual adjustments remain available.
   */
  readonly isAdaptiveQualityEnabled: boolean;

  /**
   * Creates a configuration for a built-in model or a service model ID.
   *
   * Unknown IDs use X2.2 media settings locally. Nonblank IDs are sent unchanged.
   *
   * @throws XmaxError If the model ID is blank.
   */
  constructor(
    model: RealtimeModel | string,
    isAdaptiveQualityEnabled: boolean = true
  ) {
    if (model.trim().length === 0) {
      throw new XmaxError(XmaxErrorCode.INVALID_CONFIGURATION, 'Model ID must not be blank');
    }
    this.model = Object.values(RealtimeModel).find((value: RealtimeModel): boolean => value === model) ??
      RealtimeModel.X2_2;
    this.isAdaptiveQualityEnabled = isAdaptiveQualityEnabled;
    modelIdsByConfiguration.set(this, model);
  }
}

/** Returns the model identifier to send when opening a session. */
export function getRequestedRealtimeModelId(configuration: RealtimeConfiguration): string {
  return modelIdsByConfiguration.get(configuration) ?? configuration.model;
}
