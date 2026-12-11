//
//  RealtimeEventRelayService.ets
//  XmaxSDK
//
//  Author: 翁跃庭 (Yueting Weng)
//  GitHub: https://github.com/Xmax-AI/XmaxSDK-HarmonyOS
//  Copyright (c) 2026 XMAX.AI PTE. LTD.
//

import { XmaxError, XmaxErrorCode } from '../../foundation/errors/XmaxError';
import { XmaxLogger } from '../../foundation/logging/XmaxLogger';
import { RequestCancellation } from '../../foundation/runtime/RequestCancellation';
import { ApiServicing } from '../network/ApiServicing';
import { realtimeElapsedDescription, realtimeUptimeMilliseconds } from './RealtimeTiming';

/** An idempotent command addressed to one server session and model instance. */
interface RealtimeRelayRequest {
  /** The target server session. */
  sessionId: string;
  /** The model instance identifier returned as modelUid. */
  modelId: string;
  /** The complete room command, including its original xid. */
  data: Record<string, Object>;
}

/** The server's receipt for a relayed command. */
interface RealtimeRelayReceipt {
  /** The echoed command identifier. */
  xid?: string;
  /** Whether this delivery was newly accepted. */
  accepted?: boolean;
}

/** Submits a complete realtime room command through the Xmax HTTP relay. */
export class RealtimeEventRelayService {

  /** The authenticated API for the current realtime environment. */
  private readonly apiService: ApiServicing;

  /** Creates the relay transport using the realtime API environment. */
  constructor(
    apiService: ApiServicing
  ) {
    this.apiService = apiService;
  }

  /** Submits a command and validates its receipt, including duplicate deliveries. */
  async relay(
    sessionId: string,
    modelId: string,
    message: string,
    cancellation: RequestCancellation,
    timeoutMs?: number
  ): Promise<void> {
    const data = JSON.parse(message) as Record<string, Object>;
    const body: RealtimeRelayRequest = { sessionId, modelId, data };
    const startedAt: number = realtimeUptimeMilliseconds();
    const receipt = await this.apiService.post<RealtimeRelayReceipt | null>(
      '/client-event/relay',
      body,
      cancellation,
      timeoutMs
    );
    cancellation.ensureActive();
    if (receipt === null || typeof receipt !== 'object' || typeof receipt.xid !== 'string' ||
      receipt.xid !== data['xid'] ||
      typeof receipt.accepted !== 'boolean') {
      throw new XmaxError(XmaxErrorCode.API_ERROR, 'Server returned an invalid generation command receipt');
    }
    const elapsed: string = realtimeElapsedDescription(startedAt);
    XmaxLogger.info(
      (): string => `HTTP 信令转发 (HTTP Signaling Relay)\n├─ event: ${data['event']}, xid: ${receipt.xid}\n` +
        `├─ sessionId: ${sessionId}, modelId: ${modelId}\n└─ accepted: ${receipt.accepted}, elapsed: ${elapsed}`,
      'Room'
    );
  }
}
