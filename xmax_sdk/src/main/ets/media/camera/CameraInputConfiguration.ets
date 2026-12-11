//
//  CameraInputConfiguration.ets
//  XmaxSDK
//
//  Author: 翁跃庭 (Yueting Weng)
//  GitHub: https://github.com/Xmax-AI/XmaxSDK-HarmonyOS
//  Copyright (c) 2026 XMAX.AI PTE. LTD.
//

import { RealtimeCamera, RealtimeMicrophone } from '../../service/realtime/RealtimeCameraInputs';
import { RealtimeCameraRotation } from '../../service/realtime/RealtimeCameraRotation';

/** Camera input settings retained with a local stream. */
export interface CameraInputConfiguration {
  readonly camera?: RealtimeCamera;
  readonly microphone: RealtimeMicrophone;
  readonly rotation: RealtimeCameraRotation;
  readonly mirror?: boolean;
  readonly warmupMs: number;
  readonly fixedFraming: boolean;
}
