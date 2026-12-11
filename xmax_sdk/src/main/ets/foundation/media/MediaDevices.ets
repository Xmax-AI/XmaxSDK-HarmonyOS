//
//  MediaDevices.ets
//  XmaxSDK
//
//  Author: 翁跃庭 (Yueting Weng)
//  GitHub: https://github.com/Xmax-AI/XmaxSDK-HarmonyOS
//  Copyright (c) 2026 XMAX.AI PTE. LTD.
//

import { common } from '@kit.AbilityKit';
import { audio } from '@kit.AudioKit';
import { camera } from '@kit.CameraKit';
import { CameraPosition } from './camera/CameraPosition';

/** A camera available for capture. */
export class CameraDevice {
  /** The ID used to select this camera. */
  readonly id: string;
  readonly name: string;
  /** The camera position, if CameraKit reports front or rear. */
  readonly position?: CameraPosition;
  /** Whether the camera is attached externally or provided by another device. */
  readonly isExternal: boolean;

  constructor(id: string, name: string, position: CameraPosition | undefined, isExternal: boolean) {
    this.id = id;
    this.name = name;
    this.position = position;
    this.isExternal = isExternal;
  }
}

/** An audio input available to the application. */
export class MicrophoneDevice {
  /** The ID used to select this audio input. */
  readonly id: string;
  readonly name: string;
  /** The platform audio device type as a string. */
  readonly type: string;

  constructor(id: string, name: string, type: string) {
    this.id = id;
    this.name = name;
    this.type = type;
  }
}

/** Queries capture devices without starting capture. */
export class MediaDevices {
  /** Lists the cameras visible to CameraKit in the supplied application context. */
  static async listCameraDevices(context: common.Context): Promise<CameraDevice[]> {
    return camera.getCameraManager(context).getSupportedCameras().map(describeCameraDevice);
  }

  /** Lists selectable media inputs on API 21 and available system inputs on earlier versions. */
  static async listMicrophoneDevices(): Promise<MicrophoneDevice[]> {
    const manager: audio.AudioManager = audio.getAudioManager();
    const session: audio.AudioSessionManager = manager.getSessionManager();
    const devices: audio.AudioDeviceDescriptors = typeof session.selectMediaInputDevice === 'function' ?
      session.getAvailableDevices(audio.DeviceUsage.MEDIA_INPUT_DEVICES) :
      manager.getRoutingManager().getDevicesSync(audio.DeviceFlag.INPUT_DEVICES_FLAG);
    return devices.map((device: audio.AudioDeviceDescriptor): MicrophoneDevice =>
      new MicrophoneDevice(String(device.id), device.name, String(device.deviceType)));
  }
}

/** Converts a CameraKit device to the SDK's public camera description. */
export function describeCameraDevice(device: camera.CameraDevice): CameraDevice {
  let position: CameraPosition | undefined;
  switch (device.cameraPosition) {
    case camera.CameraPosition.CAMERA_POSITION_FRONT:
      position = CameraPosition.FRONT;
      break;
    case camera.CameraPosition.CAMERA_POSITION_BACK:
      position = CameraPosition.BACK;
      break;
  }
  const isExternal: boolean = device.connectionType !== undefined &&
    device.connectionType !== camera.ConnectionType.CAMERA_CONNECTION_BUILT_IN;
  const name: string = device.hostDeviceName ||
    (position === CameraPosition.FRONT ? 'Front camera' : position === CameraPosition.BACK ? 'Rear camera' : device.cameraId);
  return new CameraDevice(device.cameraId, name, position, isExternal);
}
