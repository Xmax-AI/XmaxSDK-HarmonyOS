//
//  RealtimeCameraInputs.ets
//  XmaxSDK
//
//  Author: 翁跃庭 (Yueting Weng)
//  GitHub: https://github.com/Xmax-AI/XmaxSDK-HarmonyOS
//  Copyright (c) 2026 XMAX.AI PTE. LTD.
//

import { XmaxError, XmaxErrorCode } from '../../foundation/errors/XmaxError';
import { CameraPosition } from '../../foundation/media/camera/CameraPosition';

/** Selects a camera by position or by an ID returned by MediaDevices.listCameraDevices. */
export class RealtimeCamera {
  readonly cameraPosition?: CameraPosition;
  readonly deviceId?: string;

  private constructor(cameraPosition?: CameraPosition, deviceId?: string) {
    this.cameraPosition = cameraPosition;
    this.deviceId = deviceId;
  }

  static position(position: CameraPosition): RealtimeCamera {
    return new RealtimeCamera(position);
  }

  static device(id: string): RealtimeCamera {
    return new RealtimeCamera(undefined, requireDeviceId(id));
  }
}

/** Selects the microphone used when a local camera stream connects. */
export class RealtimeMicrophone {
  /** Leaves microphone capture disabled. */
  static readonly DISABLED: RealtimeMicrophone = new RealtimeMicrophone(false);

  /** Uses the system's current audio input routing. */
  static readonly SYSTEM_DEFAULT: RealtimeMicrophone = new RealtimeMicrophone(true);

  readonly isEnabled: boolean;
  readonly deviceId?: string;

  private constructor(isEnabled: boolean, deviceId?: string) {
    this.isEnabled = isEnabled;
    this.deviceId = deviceId;
  }

  /** Selects an input by its MediaDevices ID. Device selection requires API 21 or later. */
  static device(id: string): RealtimeMicrophone {
    return new RealtimeMicrophone(true, requireDeviceId(id));
  }
}

function requireDeviceId(id: string): string {
  if (id.trim().length === 0) {
    throw new XmaxError(XmaxErrorCode.INVALID_CONFIGURATION, 'Capture device ID must not be blank');
  }
  return id;
}
