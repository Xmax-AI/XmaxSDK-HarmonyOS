//
//  RealtimeMediaFrame.ets
//  XmaxSDK
//
//  Author: 翁跃庭 (Yueting Weng)
//  GitHub: https://github.com/Xmax-AI/XmaxSDK-HarmonyOS
//
//  Copyright (c) 2026 XMAX.AI PTE. LTD.
//

import { RealtimeVideoFrame } from '../../foundation/media/video/RealtimeVideoFrame';

/** Signed little-endian interleaved PCM16 for remote output or external input. */
export class RealtimeAudioFrame {

  /** The PCM bytes; SDK-delivered output owns a copy valid after callback return. */
  readonly data: Uint8Array;

  /** The number of samples per second in each channel. */
  readonly sampleRate: number;

  /** The number of interleaved audio channels. */
  readonly channels: number;

  /** The number of samples in each channel of this packet. */
  readonly samplesPerChannel: number;

  /** The first sample's time in microseconds on the receiver clock or the external producer's clock. */
  readonly timestampUs: number;

  /** The exact packet duration derived from its sample count, in microseconds. */
  get durationUs(): number {
    return this.samplesPerChannel * 1000000 / this.sampleRate;
  }

  /** Creates a PCM packet with an assigned media time. */
  constructor(
    data: Uint8Array,
    sampleRate: number,
    channels: number,
    samplesPerChannel: number,
    timestampUs: number
  ) {
    this.data = data;
    this.sampleRate = sampleRate;
    this.channels = channels;
    this.samplesPerChannel = samplesPerChannel;
    this.timestampUs = timestampUs;
  }
}

/**
 * One audio or video packet, delivered in arrival order rather than cross-track time order.
 *
 * Downlink audio and video share the receiver's monotonic time basis. Use one origin for both
 * tracks when recording. Audio time advances by sample count between discontinuities.
 * Submitted video frames retain the source presentation timestamp.
 * Media buffers remain valid after callback return and must be treated as read-only.
 */
export class RealtimeMediaFrame {

  /** The opaque local or result binding identity, renewed for each replacement binding. */
  readonly streamId: string;

  /** Whether this track starts, changes format or clock, or follows discarded output. */
  readonly isDiscontinuous: boolean;

  /** The copied remote PCM packet or processed video frame. */
  readonly content: RealtimeAudioFrame | RealtimeVideoFrame;

  /** The task identifier carried by the video frame, when available. */
  readonly taskId?: string;

  /** The input frame number within that task, when supplied as an exact integer in the frame's SEI. */
  readonly frameId?: number;

  /** The packet's media time, in microseconds; not a wall-clock or source-file timecode. */
  get timestampUs(): number {
    return this.content.timestampUs;
  }

  /** The audio packet duration, in microseconds; video frame duration is not supplied by RTC. */
  get durationUs(): number | undefined {
    return this.content instanceof RealtimeAudioFrame ? this.content.durationUs : undefined;
  }

  /** Creates a remote output event for one result binding. */
  constructor(
    streamId: string,
    isDiscontinuous: boolean,
    content: RealtimeAudioFrame | RealtimeVideoFrame,
    taskId?: string,
    frameId?: number
  ) {
    this.streamId = streamId;
    this.isDiscontinuous = isDiscontinuous;
    this.content = content;
    if (content instanceof RealtimeVideoFrame) {
      this.taskId = taskId;
      this.frameId = frameId;
    }
  }
}

/**
 * Receives serialized media on the ArkTS event loop; move expensive work to a Worker.
 *
 * @param frame One packet, not a synchronized audio/video pair.
 */
export type RealtimeMediaFrameListener = (
  frame: RealtimeMediaFrame
) => void;
