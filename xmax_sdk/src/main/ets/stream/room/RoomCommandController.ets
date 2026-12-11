//
//  RoomCommandController.ets
//  XmaxSDK
//
//  Author: 翁跃庭 (Yueting Weng)
//  GitHub: https://github.com/Xmax-AI/XmaxSDK-HarmonyOS
//  Copyright (c) 2026 XMAX.AI PTE. LTD.
//

import { util } from '@kit.ArkTS';
import { ErrorMessageFormatter } from '../../foundation/errors/ErrorMessageFormatter';
import { XmaxError, XmaxErrorCode } from '../../foundation/errors/XmaxError';
import { XmaxLogger } from '../../foundation/logging/XmaxLogger';
import { RequestCancellation } from '../../foundation/runtime/RequestCancellation';
import { RealtimeStartup } from '../../service/realtime/RealtimeStartup';
import { realtimeElapsedDescription, realtimeUptimeMilliseconds } from '../../service/realtime/RealtimeTiming';

/** Retry offsets from the first RTC submission, in milliseconds. */
const RTC_RETRY_DELAYS_MS: number[] = [300, 1000, 3000, 3300, 4000];

/** The deadline for RTC receipts and retransmission. */
const RTC_RECEIPT_DEADLINE_MS: number = 6000;

/** The generation commands that can use redundant delivery. */
export enum RoomCommandKind {
  /** Starts a generation task. */
  START = 'start',
  /** Updates the conditions for a task. */
  CHANGE_CONDITION = 'change_condition',
  /** Updates the returned video dimensions. */
  CHANGE_TARGET_SIZE = 'change_target_size'
}

/** Serializes one command using the shared identifier. */
type RoomCommandEncoder = (xid: string) => string;

/** Submits one serialized command over RTC or HTTP. */
export type RoomCommandTransport = (
  message: string,
  cancellation: RequestCancellation,
  timeoutMs?: number
) => Promise<void>;

/** An immutable command and its transport lifetime. */
class RoomCommand {

  /** The command kind used for supersession. */
  readonly kind: RoomCommandKind;

  /** The task owning this command. */
  readonly taskId: string;

  /** The deduplication identifier shared by both transports and every retry. */
  readonly xid: string;

  /** The identical wire payload sent on each attempt. */
  readonly message: string;

  /** Ensures the caller still owns the command before its first successful send. */
  readonly ensureCurrent: () => void;

  /** The startup deadline inherited by the HTTP copy of this command. */
  readonly startup?: RealtimeStartup;

  /** Resolves for the first successful delivery or rejects when delivery ends. */
  readonly result: Promise<void>;

  /** Completes the current command's result. */
  resolve: () => void = (): void => {};

  /** Rejects the current command's result. */
  reject: (error: XmaxError) => void = (_error: XmaxError): void => {};

  /** Cancels the original VeRTC submission independently of any retransmissions. */
  readonly initialCancellation: RequestCancellation = new RequestCancellation();

  /** Cancels VeRTC retries without interrupting an unresolved original submission. */
  readonly retryCancellation: RequestCancellation = new RequestCancellation();

  /** Cancels the independent HTTP request. */
  readonly relayCancellation: RequestCancellation = new RequestCancellation();

  /** Scheduled RTC retries and the RTC receipt deadline. */
  readonly timers: number[] = [];

  /** Whether an initial RTC attempt has started and the retry window remains open. */
  retrying: boolean = false;

  /** The number of submissions to the RTC transport. */
  attempts: number = 0;

  /** Whether the original RTC transport result is still pending. */
  initialPending: boolean = false;

  /** Whether the HTTP transport still owns a pending request. */
  relayPending: boolean = false;

  /** Whether a transport successfully submitted the command. */
  delivered: boolean = false;

  /** The first RTC transport failure. */
  rtcFailure: XmaxError | undefined = undefined;

  /** The failure of the independent relay request, if any. */
  relayFailure: XmaxError | undefined = undefined;

  /** Captures a command and its wire payload before queueing any sends. */
  constructor(
    kind: RoomCommandKind,
    taskId: string,
    encode: RoomCommandEncoder,
    ensureCurrent: () => void,
    startup?: RealtimeStartup
  ) {
    this.kind = kind;
    this.taskId = taskId;
    this.xid = util.generateRandomUUID(true);
    this.message = encode(this.xid);
    this.ensureCurrent = ensureCurrent;
    this.startup = startup;
    this.result = new Promise<void>((resolve: () => void, reject: (error: XmaxError) => void): void => {
      this.resolve = resolve;
      this.reject = reject;
    });
  }
}

/** Orders initial sends, retries RTC, and releases callers on the first successful transport. */
export class RoomCommandController {

  /** The pending commands indexed by their server receipt identifier. */
  private readonly commands: Map<string, RoomCommand> = new Map();

  /** Advances initial submissions after the previous command's first delivery or failure. */
  private sendTail: Promise<void> | null = null;

  /** Whether this room still accepts new commands. */
  private closed: boolean = false;

  /** The RTC transport used for the original attempt and retries. */
  private readonly sendRtc: RoomCommandTransport;

  /** The HTTP transport enabling redundant delivery for the current model. */
  private readonly relay: RoomCommandTransport | undefined;

  /** Creates a command controller for one RTC room. */
  constructor(
    sendRtc: RoomCommandTransport,
    relay?: RoomCommandTransport
  ) {
    this.sendRtc = sendRtc;
    this.relay = relay;
  }

  /** Queues a command, cancelling older work superseded by this submission. */
  send(
    kind: RoomCommandKind,
    taskId: string,
    encode: RoomCommandEncoder,
    ensureCurrent: () => void = (): void => {},
    startup?: RealtimeStartup
  ): Promise<void> {
    if (this.closed) {
      throw new XmaxError(XmaxErrorCode.CANCELLED, 'RTC command room is closed');
    }
    ensureCurrent();
    const command = new RoomCommand(kind, taskId, encode, ensureCurrent, startup);
    this.commands.forEach((previous: RoomCommand): void => {
      if (kind === RoomCommandKind.START || (previous.taskId === taskId && previous.kind === kind)) {
        this.cancelCommand(previous);
      }
    });
    this.commands.set(command.xid, command);

    const completion: Promise<void> = command.result.then((): void => {}, (_error: Object): void => {});
    const previous: Promise<void> | null = this.sendTail;
    // A superseded queued command still carries the ordering barrier of the commands ahead of it.
    const tail: Promise<void> = previous === null ? completion :
      previous.then((): void => this.begin(command)).then((): Promise<void> => completion);
    this.sendTail = tail;
    void tail.then((): void => {
      if (this.sendTail === tail) {
        this.sendTail = null;
      }
    });
    if (previous === null) {
      this.begin(command);
    }
    return command.result;
  }

  /** Stops redundant RTC attempts after a valid service receipt. */
  acknowledge(
    xid: string,
    count: number
  ): void {
    const command: RoomCommand | undefined = this.commands.get(xid);
    if (command !== undefined && command.retrying && command.attempts > 0 && this.ensureCurrent(command)) {
      XmaxLogger.info(
        (): string => '房间信令已确认 (Room Signaling Acknowledged)\n' +
          `├─ ${XmaxLogger.localized('类型：', 'Type: ')}xid_ack\n` +
          `├─ ${XmaxLogger.localized('命令：', 'Command: ')}${command.kind}\n` +
          `├─ xid: ${xid}\n├─ count: ${count}\n` +
          `└─ ${XmaxLogger.localized('发送次数：', 'Attempts: ')}${command.attempts}`,
        'Room'
      );
      this.stopRetries(command);
    }
  }

  /** Cancels commands for one ended task, or all commands on room exit. */
  cancel(
    taskId?: string
  ): void {
    this.commands.forEach((command: RoomCommand): void => {
      if (taskId === undefined || command.taskId === taskId) {
        this.cancelCommand(command);
      }
    });
    if (taskId === undefined) {
      this.sendTail = null;
    }
  }

  /** Permanently invalidates commands when leaving the room. */
  close(): void {
    this.closed = true;
    this.cancel();
  }

  /** Starts the original send and, when supported, the two RTC retry rounds and HTTP relay. */
  private begin(
    command: RoomCommand
  ): void {
    if (!this.owns(command) || !this.ensureCurrent(command)) {
      return;
    }
    const relay: RoomCommandTransport | undefined = this.relay;
    if (relay !== undefined) {
      command.retrying = true;
      command.relayPending = true;
      for (const delay of RTC_RETRY_DELAYS_MS) {
        command.timers.push(setTimeout((): void => { void this.sendRtcAttempt(command, false); }, delay));
      }
      command.timers.push(setTimeout((): void => {
        if (command.retrying) {
          XmaxLogger.warn(
            `RTC command ACK not received after ${RTC_RECEIPT_DEADLINE_MS} ms; retries stopped: ${command.kind}, xid: ${command.xid}`,
            'Room'
          );
          this.stopRetries(command);
        }
      }, RTC_RECEIPT_DEADLINE_MS));
    }
    command.initialPending = true;
    void this.sendRtcAttempt(command, true);
    if (relay !== undefined && this.owns(command)) {
      void this.relayCommand(command, relay);
    }
  }

  /** Submits the original VeRTC attempt or a retransmission during the retry window. */
  private async sendRtcAttempt(
    command: RoomCommand,
    initial: boolean
  ): Promise<void> {
    if (!this.owns(command) || (!initial && !command.retrying) || !this.ensureCurrent(command)) {
      return;
    }
    try {
      command.attempts++;
      await this.sendRtc(command.message, initial ? command.initialCancellation : command.retryCancellation);
      if (this.owns(command) && (initial || command.retrying)) {
        this.deliver(command);
      }
    } catch (error) {
      if (this.owns(command) && (initial || command.retrying)) {
        const failure: XmaxError = XmaxError.from(error);
        command.rtcFailure = command.rtcFailure ?? failure;
        if (!initial && failure.code !== XmaxErrorCode.CANCELLED) {
          XmaxLogger.warn(`RTC command retry send failed: ${command.kind}, xid: ${command.xid}`, 'Room');
        }
      }
    } finally {
      if (initial) {
        command.initialPending = false;
        this.finishIfIdle(command);
      }
    }
  }

  /** Submits HTTP independently of RTC receipts, until the command is superseded or the room ends. */
  private async relayCommand(
    command: RoomCommand,
    relay: RoomCommandTransport
  ): Promise<void> {
    const startedAt: number = realtimeUptimeMilliseconds();
    try {
      if (!this.ensureCurrent(command)) {
        return;
      }
      await relay(command.message, command.relayCancellation, command.startup?.requestTimeoutMs);
      if (this.owns(command)) {
        this.deliver(command);
      }
    } catch (error) {
      if (this.owns(command)) {
        const failure: XmaxError = XmaxError.from(error);
        command.relayFailure = failure;
        if (failure.code !== XmaxErrorCode.CANCELLED) {
          const elapsed: string = realtimeElapsedDescription(startedAt);
          XmaxLogger.warn(
            (): string => 'HTTP 信令转发失败 (HTTP Signaling Relay Failed)\n' +
              `├─ event: ${command.kind}, xid: ${command.xid}\n├─ elapsed: ${elapsed}\n` +
              `└─ ${ErrorMessageFormatter.format(error)}`,
            'Room'
          );
        }
      }
    } finally {
      command.relayPending = false;
      this.finishIfIdle(command);
    }
  }

  /** Resolves the caller after either transport succeeds, keeping the independent relay alive. */
  private deliver(
    command: RoomCommand
  ): void {
    if (!command.delivered && this.ensureCurrent(command)) {
      command.delivered = true;
      command.resolve();
      if (!command.retrying) {
        this.stopRetries(command);
      }
    }
  }

  /** Stops RTC retransmissions, keeping any unresolved original send and HTTP request alive. */
  private stopRetries(
    command: RoomCommand
  ): void {
    command.retrying = false;
    command.timers.forEach((timer: number): void => clearTimeout(timer));
    command.timers.length = 0;
    command.retryCancellation.cancel();
    if (command.delivered) {
      command.initialCancellation.cancel();
    }
    this.finishIfIdle(command);
  }

  /** Releases a finished command and reports total delivery failure. */
  private finishIfIdle(
    command: RoomCommand
  ): void {
    if (!this.owns(command) || command.retrying || command.initialPending || command.relayPending) {
      return;
    }
    if (command.delivered) {
      this.commands.delete(command.xid);
    } else {
      this.failCommand(command, command.rtcFailure ?? command.relayFailure ??
        new XmaxError(XmaxErrorCode.TIMEOUT, 'Generation command delivery timed out'));
    }
  }

  /** Invalidates dependent condition and size changes when their start command fails. */
  private failCommand(
    command: RoomCommand,
    error: XmaxError
  ): void {
    if (command.kind === RoomCommandKind.START) {
      this.commands.forEach((other: RoomCommand): void => {
        if (other !== command && other.taskId === command.taskId) {
          this.cancelCommand(other);
        }
      });
    }
    this.cancelCommand(command, error);
  }

  /** Cancels both transports and invalidates late results. */
  private cancelCommand(
    command: RoomCommand,
    error: XmaxError = new XmaxError(XmaxErrorCode.CANCELLED, 'Generation command was superseded or stopped')
  ): void {
    this.commands.delete(command.xid);
    this.stopRetries(command);
    command.initialCancellation.cancel();
    command.relayCancellation.cancel();
    command.reject(error);
  }

  /** Verifies operation ownership until the command is submitted successfully. */
  private ensureCurrent(
    command: RoomCommand
  ): boolean {
    try {
      if (!command.delivered) {
        command.ensureCurrent();
      }
      return true;
    } catch (error) {
      this.failCommand(command, XmaxError.from(error));
      return false;
    }
  }

  /** Checks that a command still belongs to this controller. */
  private owns(
    command: RoomCommand
  ): boolean {
    return this.commands.get(command.xid) === command;
  }
}
