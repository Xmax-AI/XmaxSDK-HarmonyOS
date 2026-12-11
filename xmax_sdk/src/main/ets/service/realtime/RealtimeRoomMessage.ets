//
//  RealtimeRoomMessage.ets
//  XmaxSDK
//
//  Author: 翁跃庭 (Yueting Weng)
//  GitHub: https://github.com/Xmax-AI/XmaxSDK-HarmonyOS
//
//  Copyright (c) 2026 XMAX.AI PTE. LTD.
//

/** A decoded event received from another user in the active RTC room. */
export class RealtimeRoomMessage {

  /** The RTC account that sent the message. */
  readonly senderUserId: string;

  /** Whether the sender matches the generation service account assigned to the room. */
  readonly isFromGenerationService: boolean;

  /** The event name carried by the message. */
  readonly event: string;

  /** The generation task identifier from the uid field, when present. */
  readonly taskId?: string;

  /** The original UTF-8 JSON bytes, owned by this message. */
  readonly payload: Uint8Array;

  constructor(
    senderUserId: string,
    isFromGenerationService: boolean,
    event: string,
    payload: Uint8Array,
    taskId?: string
  ) {
    this.senderUserId = senderUserId;
    this.isFromGenerationService = isFromGenerationService;
    this.event = event;
    this.payload = payload;
    this.taskId = taskId;
  }
}

/** Receives room messages serially on the ArkTS event loop. */
export type RealtimeRoomMessageListener = (message: RealtimeRoomMessage) => void;
