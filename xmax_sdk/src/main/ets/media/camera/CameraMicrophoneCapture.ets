//
//  CameraMicrophoneCapture.ets
//  XmaxSDK
//
//  Author: 翁跃庭 (Yueting Weng)
//  GitHub: https://github.com/Xmax-AI/XmaxSDK-HarmonyOS
//  Copyright (c) 2026 XMAX.AI PTE. LTD.
//

import { audio } from '@kit.AudioKit';
import { XmaxError, XmaxErrorCode, XmaxErrorListener } from '../../foundation/errors/XmaxError';
import { XmaxLogger } from '../../foundation/logging/XmaxLogger';
import { AudioFrame } from '../../foundation/media/audio/AudioFrame';
import { RtcManaging } from '../../foundation/rtc/RtcManaging';
import { RealtimeAudioFrame } from '../../service/realtime/RealtimeMediaFrame';
import { StreamControlling } from '../../stream/StreamControlling';
import { MediaTimeline } from '../MediaTimeline';
import { ExternalAudioFrameConverter } from '../external/ExternalAudioFrameConverter';

interface InputRoute {
  readonly session: audio.AudioSessionManager;
  readonly deviceId: string;
  readonly previousDevice: audio.AudioDeviceDescriptor;
}

/** Captures a selected media input for VeRTC's external audio source. */
export class CameraMicrophoneCapture {
  private readonly rtcManager: RtcManaging;
  private readonly streamController: StreamControlling;
  private readonly errorListener: XmaxErrorListener;
  private capturer: audio.AudioCapturer | null = null;
  private route: InputRoute | null = null;
  private rtcStarted: boolean = false;
  private forwarding: boolean = false;
  private revision: number = 0;

  constructor(
    rtcManager: RtcManaging,
    streamController: StreamControlling,
    errorListener: XmaxErrorListener
  ) {
    this.rtcManager = rtcManager;
    this.streamController = streamController;
    this.errorListener = errorListener;
  }

  /** Checks that a selected device can be used without starting capture. */
  static validateDevice(deviceId: string): void {
    CameraMicrophoneCapture.requireDevice(CameraMicrophoneCapture.requireSession(), deviceId);
  }

  async start(deviceId: string): Promise<void> {
    const revision: number = ++this.revision;
    const session: audio.AudioSessionManager = CameraMicrophoneCapture.requireSession();
    const device: audio.AudioDeviceDescriptor = CameraMicrophoneCapture.requireDevice(session, deviceId);
    this.route = {
      session: session,
      deviceId: deviceId,
      previousDevice: session.getSelectedMediaInputDevice()
    };

    try {
      await session.selectMediaInputDevice(device);
      this.ensureCurrent(revision);
      const capturer: audio.AudioCapturer = await audio.createAudioCapturer({
        streamInfo: {
          samplingRate: audio.AudioSamplingRate.SAMPLE_RATE_48000,
          channels: audio.AudioChannel.CHANNEL_1,
          sampleFormat: audio.AudioSampleFormat.SAMPLE_FORMAT_S16LE,
          encodingType: audio.AudioEncodingType.ENCODING_TYPE_RAW
        },
        capturerInfo: { source: audio.SourceType.SOURCE_TYPE_MIC, capturerFlags: 0 }
      });
      this.capturer = capturer;
      this.ensureCurrent(revision);
      this.watchInput(capturer, deviceId);
      this.forwardSamples(capturer);
      await capturer.start();
      this.ensureCurrent(revision);
      if (!capturer.getCurrentInputDevices().some((input: audio.AudioDeviceDescriptor): boolean =>
        String(input.id) === deviceId)) {
        throw new XmaxError(XmaxErrorCode.OPERATION_NOT_ALLOWED, 'The requested microphone is not active');
      }

      this.rtcStarted = true;
      this.rtcManager.startExternalAudioSource();
      this.forwarding = true;
    } catch (error) {
      try {
        await this.stop();
      } catch (cleanupError) {
        XmaxLogger.warn(`Failed to clean up microphone capture: ${XmaxError.from(cleanupError).message}`, 'Camera');
      }
      throw XmaxError.from(error);
    }
  }

  /** Invalidates callbacks before releasing capture, RTC publication input, and the device selection. */
  async stop(): Promise<void> {
    this.suspend();
    const capturer: audio.AudioCapturer | null = this.capturer;
    try {
      if (this.rtcStarted) {
        this.rtcManager.stopExternalAudioSource();
        this.rtcStarted = false;
      }
    } finally {
      try {
        if (capturer !== null) {
          try {
            if (capturer.state === audio.AudioState.STATE_RUNNING) {
              await capturer.stop();
            }
          } finally {
            await capturer.release();
            this.capturer = null;
          }
        }
      } finally {
        await this.restoreRoute();
      }
    }
  }

  /** Stops forwarding frames while the lifecycle waits for capture cleanup. */
  suspend(): void {
    this.revision++;
    this.forwarding = false;
  }

  private ensureCurrent(revision: number): void {
    if (revision !== this.revision) {
      throw new XmaxError(XmaxErrorCode.CANCELLED, 'Microphone capture was stopped');
    }
  }

  private watchInput(capturer: audio.AudioCapturer, deviceId: string): void {
    capturer.on('inputDeviceChange', (devices: audio.AudioDeviceDescriptors): void => {
      if (this.capturer === capturer && this.forwarding &&
        !devices.some((device: audio.AudioDeviceDescriptor): boolean => String(device.id) === deviceId)) {
        this.forwarding = false;
        this.errorListener(new XmaxError(XmaxErrorCode.OPERATION_NOT_ALLOWED, 'The selected microphone was disconnected'));
      }
    });
  }

  private forwardSamples(capturer: audio.AudioCapturer): void {
    const converter = new ExternalAudioFrameConverter();
    let timestampUs: number | undefined;
    capturer.on('readData', (buffer: ArrayBuffer): void => {
      if (this.capturer !== capturer || !this.forwarding || buffer.byteLength === 0) {
        return;
      }

      const samples: number = buffer.byteLength / 2;
      const durationUs: number = samples * 1000000 / AudioFrame.SAMPLE_RATE;
      const sampleTimeUs: number = timestampUs ?? Math.max(0, MediaTimeline.currentTimestampUs() - durationUs);
      timestampUs = sampleTimeUs + durationUs;
      try {
        converter.append(new RealtimeAudioFrame(
          new Uint8Array(buffer), AudioFrame.SAMPLE_RATE, AudioFrame.CHANNEL_COUNT, samples, sampleTimeUs
        ), (frame: AudioFrame): void => this.streamController.pushLocalAudioFrame(frame));
      } catch (error) {
        this.forwarding = false;
        this.errorListener(XmaxError.from(error));
      }
    });
  }

  /** Restores the previous selection if this capture still owns the current selection. */
  private async restoreRoute(): Promise<void> {
    const route: InputRoute | null = this.route;
    if (route === null) {
      return;
    }
    if (String(route.session.getSelectedMediaInputDevice().id) === route.deviceId) {
      if (route.previousDevice.deviceType === audio.DeviceType.INVALID) {
        await route.session.clearSelectedMediaInputDevice();
      } else {
        await route.session.selectMediaInputDevice(route.previousDevice);
      }
    }
    this.route = null;
  }

  private static requireSession(): audio.AudioSessionManager {
    const session: audio.AudioSessionManager = audio.getAudioManager().getSessionManager();
    if (typeof session.selectMediaInputDevice !== 'function') {
      throw new XmaxError(XmaxErrorCode.OPERATION_NOT_ALLOWED, 'Selecting a microphone by ID requires API 21 or later');
    }
    return session;
  }

  private static requireDevice(session: audio.AudioSessionManager, deviceId: string): audio.AudioDeviceDescriptor {
    const device: audio.AudioDeviceDescriptor | undefined = session.getAvailableDevices(audio.DeviceUsage.MEDIA_INPUT_DEVICES)
      .find((candidate: audio.AudioDeviceDescriptor): boolean => String(candidate.id) === deviceId);
    if (device === undefined) {
      throw new XmaxError(XmaxErrorCode.INVALID_CONFIGURATION, 'The requested microphone is unavailable');
    }
    return device;
  }
}
