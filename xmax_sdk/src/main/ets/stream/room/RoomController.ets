//
//  RoomController.ets
//  XmaxSDK
//
//  Author: 翁跃庭 (Yueting Weng)
//  GitHub: https://github.com/Xmax-AI/XmaxSDK-HarmonyOS
//
//  Copyright (c) 2026 XMAX.AI PTE. LTD.
//

import { util } from '@kit.ArkTS';
import { RealtimeGenerationParameters } from '../../service/realtime/RealtimeGenerationOptions';
import { ImageSize } from '../../service/media/ImageSize';
import {
  XmaxError,
  XmaxErrorCode
} from '../../foundation/errors/XmaxError';
import { XmaxLogger } from '../../foundation/logging/XmaxLogger';
import { RoomJoinConfiguration } from '../../foundation/rtc/RoomJoinConfiguration';
import { RtcManaging } from '../../foundation/rtc/RtcManaging';
import { RequestCancellation } from '../../foundation/runtime/RequestCancellation';
import { RealtimeContext } from '../../service/realtime/RealtimeContext';
import { RealtimeEventRelayService } from '../../service/realtime/RealtimeEventRelayService';
import { RealtimePoint } from '../../service/realtime/RealtimePoint';
import { RealtimeRoomMessage, RealtimeRoomMessageListener } from '../../service/realtime/RealtimeRoomMessage';
import { RealtimeSession } from '../../service/realtime/RealtimeSession';
import { RealtimeSessionConnection } from '../../service/realtime/RealtimeSessionConnection';
import { RealtimeStartup } from '../../service/realtime/RealtimeStartup';
import { RealtimeTimingStage } from '../../service/realtime/RealtimeTiming';
import { RealtimeVideoFormat } from '../../service/realtime/RealtimeVideoFormat';
import { RoomCommandController, RoomCommandKind, RoomCommandTransport } from './RoomCommandController';
import { RoomEvent } from './RoomEvent';
import { RoomHeartbeat } from './RoomHeartbeat';
import { RoomControlling, RoomMessageFields } from './RoomControlling';

/** Room event fields used for log formatting. */
interface LoggedRoomEvent {

  // Room signaling event name

  /** The room signaling event name. */
  event?: string;
}

/** Manages RTC room lifecycle, heartbeats, and generation signaling. */
export class RoomController implements RoomControlling {

  // Room transport, heartbeat, and timing dependencies

  /** The adapter for RTC engine, room, and media services. */
  private readonly rtcManager: RtcManaging;

  // Stream components

  /** The room heartbeat scheduler. */
  private readonly heartbeat: RoomHeartbeat;

  /** The HTTP command relay for models supporting redundant signaling. */
  private readonly relayService?: RealtimeEventRelayService;

  /** Generation commands belonging to the current room. */
  private commands: RoomCommandController | null = null;

  // Room user identities

  /** The current room's local user identifier. */
  private localUserId: string = '';

  /** The result publisher that can acknowledge commands, when provided by the session. */
  private botName: string = '';

  /** The application listener retained across room connections. */
  private messageListener: RealtimeRoomMessageListener | null = null;

  /**
   * Creates a room controller.
   *
   * @param rtcManager The RTC manager for room connections and messaging.
   * @param relayService The optional relay for redundant generation commands.
   */
  constructor(
    rtcManager: RtcManaging,
    relayService?: RealtimeEventRelayService
  ) {
    this.rtcManager = rtcManager;
    this.heartbeat = new RoomHeartbeat(rtcManager);
    this.relayService = relayService;
  }

  /**
   * Joins the RTC room and starts room heartbeats.
   *
   * The Promise fulfills after joining the room.
   *
   * @param connection The room connection information.
   * @param ensureActive The callback checking connection operation validity.
   * @param session The server session and model instance receiving relayed commands.
   * @param startup The generation request owning this room join, if any.
   */
  async join(
    connection: RealtimeSessionConnection,
    ensureActive: () => void,
    session?: RealtimeSession,
    startup?: RealtimeStartup
  ): Promise<void> {
    ensureActive();

    this.heartbeat.stop();
    this.commands?.close();
    this.commands = null;
    this.localUserId = '';
    this.botName = '';

    startup?.recordStage(RealtimeTimingStage.ROOM_JOIN);
    await this.rtcManager.joinRoom(new RoomJoinConfiguration(
      connection.roomId,
      connection.userId,
      connection.token
    ));
    startup?.recordStage();
    ensureActive();

    this.localUserId = connection.userId;
    this.botName = connection.botName ?? '';
    this.commands = this.createCommands(session);
    this.heartbeat.start(connection.userId);
  }

  /**
   * Stops heartbeats and leaves the RTC room.
   *
   * The Promise fulfills after leaving the room.
   */
  async leave(): Promise<void> {
    this.heartbeat.stop();
    this.commands?.close();
    this.commands = null;
    this.localUserId = '';
    this.botName = '';

    await this.rtcManager.leaveRoom();
  }

  /** Binds transport and relay routing to this joined room. */
  private createCommands(
    session?: RealtimeSession
  ): RoomCommandController {
    const service: RealtimeEventRelayService | undefined = this.relayService;
    const relay: RoomCommandTransport | undefined = service === undefined ? undefined :
      async (message: string, cancellation: RequestCancellation, timeoutMs?: number): Promise<void> => {
        const modelId: string | undefined = session?.modelId;
        if (session === undefined || modelId === undefined) {
          throw new XmaxError(XmaxErrorCode.API_ERROR, 'Session does not contain a model instance ID for HTTP signaling relay');
        }
        await service.relay(session.id, modelId, message, cancellation, timeoutMs);
      };
    return new RoomCommandController(
      (message: string, cancellation: RequestCancellation): Promise<void> => {
        this.logSignal(message);
        return this.rtcManager.sendRoomCommand(message, cancellation);
      },
      relay
    );
  }

  /**
   * Sends the generation start signal.
   *
   * @param taskId The generation task identifier.
   * @param videoFormat The generation video format.
   * @param context The realtime generation conditions.
   * @param faceRestoration Whether to enable face restoration.
   * @param targetSize The optional result stream target dimensions.
   * @param paddingContain Whether to preserve media aspect ratio with server-side padding.
   * @param extraParams The static generation parameters passed internally by the SDK.
   */
  startGeneration(
    taskId: string,
    videoFormat: RealtimeVideoFormat,
    context: RealtimeContext,
    faceRestoration: boolean = false,
    targetSize?: ImageSize,
    paddingContain: boolean = false,
    extraParams?: RealtimeGenerationParameters,
    ensureCurrent?: () => void,
    startup?: RealtimeStartup
  ): Promise<void> {
    return this.sendCommand(
      RoomCommandKind.START,
      taskId,
      (userId: string, xid: string): string =>
        RoomEvent.start(userId, taskId, videoFormat, context, faceRestoration, targetSize, paddingContain, extraParams, xid),
      ensureCurrent,
      startup
    );
  }

  /**
   * Sends updated realtime generation conditions.
   *
   * @param taskId The generation task identifier.
   * @param videoFormat The generation video format.
   * @param context The new realtime generation conditions.
   * @param faceRestoration Whether to enable face restoration.
   * @param targetSize The optional result stream target dimensions.
   * @param paddingContain Whether to preserve media aspect ratio with server-side padding.
   * @param extraParams The static generation parameters passed internally by the SDK.
   */
  changeGenerationCondition(
    taskId: string,
    videoFormat: RealtimeVideoFormat,
    context: RealtimeContext,
    faceRestoration: boolean = false,
    targetSize?: ImageSize,
    paddingContain: boolean = false,
    extraParams?: RealtimeGenerationParameters,
    ensureCurrent?: () => void,
    startup?: RealtimeStartup
  ): Promise<void> {
    return this.sendCommand(
      RoomCommandKind.CHANGE_CONDITION,
      taskId,
      (userId: string, xid: string): string =>
        RoomEvent.changeCondition(userId, taskId, videoFormat, context, faceRestoration, targetSize, paddingContain, extraParams, xid),
      ensureCurrent,
      startup
    );
  }

  /**
   * Submits task result dimensions and bitrate without waiting for server application.
   *
   * @param taskId The current generation task identifier.
   * @param targetSize The optional result stream target dimensions.
   */
  changeTargetSize(
    taskId: string,
    targetSize: ImageSize,
    ensureCurrent?: () => void
  ): Promise<void> {
    return this.sendCommand(
      RoomCommandKind.CHANGE_TARGET_SIZE,
      taskId,
      (userId: string, xid: string): string => RoomEvent.changeTargetSize(userId, taskId, targetSize, xid),
      ensureCurrent
    );
  }

  /** Registers or removes the application room listener. */
  setRoomMessageListener(
    listener: RealtimeRoomMessageListener | null
  ): void {
    this.messageListener = listener;
  }

  /** Decodes current-room events and submits receipts from the expected result publisher. */
  receive(
    userId: string,
    message: string
  ): RoomMessageFields | undefined {
    const commands: RoomCommandController | null = this.commands;
    if (commands === null || userId.length === 0 || userId === this.localUserId) {
      return undefined;
    }
    let decoded: RoomMessageFields | null;
    try {
      decoded = JSON.parse(message) as RoomMessageFields | null;
    } catch (_error) {
      return undefined;
    }
    if (decoded === null || typeof decoded.event !== 'string') {
      return undefined;
    }
    const isFromGenerationService: boolean = this.botName === userId;
    if ((this.botName.length === 0 || isFromGenerationService) && decoded.event === 'xid_ack' &&
      typeof decoded.xid === 'string' && typeof decoded.count === 'number' &&
      Number.isSafeInteger(decoded.count) && decoded.count > 0 &&
      (decoded.user_id == null || decoded.user_id === this.localUserId)) {
      commands.acknowledge(decoded.xid, decoded.count);
    }
    const listener: RealtimeRoomMessageListener | null = this.messageListener;
    if (listener !== null) {
      try {
        listener(new RealtimeRoomMessage(
          userId,
          isFromGenerationService,
          decoded.event,
          new util.TextEncoder().encodeInto(message),
          typeof decoded.uid === 'string' ? decoded.uid : undefined
        ));
      } catch (error) {
        XmaxLogger.error('Room message listener failed: ' + XmaxError.from(error).message, 'Room');
      }
    }
    return decoded;
  }

  /** Queues one generation command in the current room. */
  private async sendCommand(
    kind: RoomCommandKind,
    taskId: string,
    encode: (userId: string, xid: string) => string,
    ensureCurrent?: () => void,
    startup?: RealtimeStartup
  ): Promise<void> {
    const userId: string = this.requireUserId();
    if (this.commands === null) {
      throw new XmaxError(XmaxErrorCode.RTC_ERROR, 'RTC room is not joined');
    }
    return this.commands.send(kind, taskId, (xid: string): string => encode(userId, xid), ensureCurrent, startup);
  }

  /**
   * Attempts to send the generation stop signal.
   *
   * @param taskId The generation task identifier.
   * @param throwOnSendFailure Whether to propagate a failed stop submission.
   */
  stopGeneration(
    taskId: string,
    throwOnSendFailure: boolean = false
  ): void {
    this.commands?.cancel(taskId.length === 0 ? undefined : taskId);
    if (taskId.length === 0 || this.localUserId.length === 0) {
      return;
    }

    try {
      this.send(RoomEvent.stop(
        this.localUserId,
        taskId
      ));
    } catch (error) {
      const xmaxError: XmaxError = XmaxError.from(error);
      if (throwOnSendFailure) {
        throw xmaxError;
      }
      XmaxLogger.error(
        `${XmaxLogger.localized("发送生成停止消息失败 (Failed to Send Generation Stop Message)\n└─ 原因：", "发送生成停止消息失败 (Failed to Send Generation Stop Message)\n└─ Reason: ")}${xmaxError.message}`,
        'Room'
      );
    }
  }

  /**
   * Sends interaction trajectories to a realtime generation task.
   *
   * @param taskId The generation task identifier.
   * @param points The trajectory points normalized to the complete processed media in [0, 1].
   */
  sendTracks(
    taskId: string,
    points: RealtimePoint[]
  ): void {
    if (taskId.length === 0 || points.length === 0) {
      return;
    }

    this.send(RoomEvent.tracks(
      this.requireUserId(),
      taskId,
      points
    ));
  }

  /**
   * Sends room signaling with structured logs.
   *
   * @param message The serialized room signal.
   */
  private send(
    message: string
  ): void {
    try {
      this.rtcManager.sendRoomMessage(message);
    } catch (error) {
      throw XmaxError.from(error);
    }
    this.logSignal(message);
  }

  /** Logs a serialized room signal. */
  private logSignal(
    message: string
  ): void {
    XmaxLogger.debug(
      (): string => this.formatSignalLog(message),
      'Room'
    );
  }

  /**
   * Formats room signaling for readable logs.
   *
   * @param message The serialized room signal.
   *
   * @returns The formatted log text.
   */
  private formatSignalLog(
    message: string
  ): string {
    try {
      const event = JSON.parse(message) as LoggedRoomEvent;
      const eventType: string = event.event ?? 'unknown';
      const formattedMessage: string = JSON.stringify(
        event,
        null,
        2
      );
      const indentedMessage: string = formattedMessage.replace(
        /\n/g,
        '\n   '
      );

      return `${XmaxLogger.localized("发送房间信令 (Send Room Signal)\n├─ 类型：", "发送房间信令 (Send Room Signal)\n├─ Type: ")}${eventType}${XmaxLogger.localized("\n└─ 内容：\n   ", "\n└─ Content: \n   ")}${indentedMessage}`;
    } catch (_error) {
      return `${XmaxLogger.localized("发送房间信令 (Send Room Signal)\n└─ 内容：", "发送房间信令 (Send Room Signal)\n└─ Content: ")}${message}`;
    }
  }

  /**
   * Returns the local user identifier for the current room.
   *
   * @returns The current local user identifier.
   */
  private requireUserId(): string {
    if (this.localUserId.length === 0) {
      throw new XmaxError(
        XmaxErrorCode.RTC_ERROR,
        'RTC room is not joined'
      );
    }
    return this.localUserId;
  }
}
