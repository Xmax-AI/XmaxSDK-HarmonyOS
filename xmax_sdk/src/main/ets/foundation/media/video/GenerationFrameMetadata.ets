//
//  GenerationFrameMetadata.ets
//  XmaxSDK
//
//  Author: 翁跃庭 (Yueting Weng)
//  GitHub: https://github.com/Xmax-AI/XmaxSDK-HarmonyOS
//
//  Copyright (c) 2026 XMAX.AI PTE. LTD.
//

import { util } from '@kit.ArkTS';

/** The legacy JSON fields carried by generated-frame SEI. */
interface LegacyGenerationFrameMetadata {
  taskId?: string;
  frameId?: number;
}

/** Generation identity carried by one decoded video frame. */
export class GenerationFrameMetadata {
  private static readonly MAXIMUM_SEI_BYTES: number = 128;

  readonly taskId: string;
  readonly frameId?: number;

  constructor(
    taskId: string,
    frameId?: number
  ) {
    this.taskId = taskId;
    this.frameId = frameId;
  }

  /** Encodes Harmony's generation SEI with its index field. */
  encode(): Uint8Array | undefined {
    const separator: string = this.taskId.includes('?') ? '&' : '?';
    const payload: string = this.frameId === undefined ? this.taskId : `${this.taskId}${separator}index=${this.frameId}`;
    const data: Uint8Array = new util.TextEncoder().encodeInto(payload);
    return data.byteLength <= GenerationFrameMetadata.MAXIMUM_SEI_BYTES ? data : undefined;
  }

  /** Reads a task identifier and its optional frame number from the frame's own SEI. */
  static decode(
    data?: ArrayBuffer
  ): GenerationFrameMetadata | undefined {
    if (data == null || data.byteLength === 0 || data.byteLength > GenerationFrameMetadata.MAXIMUM_SEI_BYTES) {
      return undefined;
    }
    try {
      const payload: string = util.TextDecoder.create('utf-8', { fatal: true }).decodeToString(new Uint8Array(data));
      if (payload.startsWith('task-')) {
        return GenerationFrameMetadata.decodeTaskIdentifier(payload);
      }

      const legacy: LegacyGenerationFrameMetadata | null = JSON.parse(payload) as LegacyGenerationFrameMetadata | null;
      if (legacy === null || typeof legacy.taskId !== 'string' || legacy.taskId.trim().length === 0) {
        return undefined;
      }
      const frameId: number | undefined = typeof legacy.frameId === 'number' && Number.isSafeInteger(legacy.frameId) ?
        legacy.frameId : undefined;
      return new GenerationFrameMetadata(legacy.taskId, frameId);
    } catch (_error) {
      return undefined;
    }
  }

  /** Extracts frameId or the legacy index while preserving the other task query parameters. */
  private static decodeTaskIdentifier(
    payload: string
  ): GenerationFrameMetadata | undefined {
    const separator: number = payload.indexOf('?');
    const baseTaskId: string = separator < 0 ? payload : payload.slice(0, separator);
    if (!/^task-[A-Za-z0-9_-]+$/.test(baseTaskId) || payload.includes('#')) {
      return undefined;
    }
    if (separator < 0) {
      return new GenerationFrameMetadata(baseTaskId);
    }

    const taskParameters: string[] = [];
    let frameValue: string | undefined;
    let legacyValue: string | undefined;
    for (const parameter of payload.slice(separator + 1).split('&')) {
      const equals: number = parameter.indexOf('=');
      const name: string = decodeURIComponent(equals < 0 ? parameter : parameter.slice(0, equals));
      const value: string = equals < 0 ? '' : parameter.slice(equals + 1);
      if (name === 'frameId') {
        frameValue = frameValue ?? value;
      } else if (name === 'index') {
        legacyValue = legacyValue ?? value;
      } else if (parameter.length > 0) {
        taskParameters.push(parameter);
      }
    }
    const taskId: string = taskParameters.length === 0 ? baseTaskId : baseTaskId + '?' + taskParameters.join('&');
    const frame: string = decodeURIComponent(frameValue ?? legacyValue ?? '');
    const frameId: number = /^[+-]?\d+$/.test(frame) ? Number(frame) : Number.NaN;
    return new GenerationFrameMetadata(taskId, Number.isSafeInteger(frameId) ? frameId : undefined);
  }
}
