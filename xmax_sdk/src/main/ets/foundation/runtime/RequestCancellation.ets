//
//  RequestCancellation.ets
//  XmaxSDK
//
//  Author: 翁跃庭 (Yueting Weng)
//  GitHub: https://github.com/Xmax-AI/XmaxSDK-HarmonyOS
//  Copyright (c) 2026 XMAX.AI PTE. LTD.
//

import { XmaxError, XmaxErrorCode } from '../errors/XmaxError';

/** Rejects a transport wait when the request is cancelled. */
type CancellationHandler = (error: XmaxError) => void;

/** Cancels owned transport waits and observes any late native completions. */
export class RequestCancellation {

  /** The cancellation reason once the request group has been cancelled. */
  private error: XmaxError | undefined = undefined;

  /** The pending waits owned by this request group. */
  private readonly handlers: Set<CancellationHandler> = new Set();

  /** Throws the cancellation error when the request group has ended. */
  ensureActive(): void {
    if (this.error !== undefined) {
      throw this.error;
    }
  }

  /** Cancels every pending wait and prevents future sends. */
  cancel(): void {
    if (this.error !== undefined) {
      return;
    }
    const error = new XmaxError(XmaxErrorCode.CANCELLED, 'Generation command was cancelled');
    this.error = error;
    this.handlers.forEach((handler: CancellationHandler): void => handler(error));
    this.handlers.clear();
  }

  /** Waits for a native result or cancellation, consuming late errors from the native Promise. */
  wait<T>(
    result: Promise<T>
  ): Promise<T> {
    return new Promise<T>((resolve: (value: T) => void, reject: (error: Object) => void): void => {
      const cancel: CancellationHandler = (error: XmaxError): void => reject(error);
      if (this.error === undefined) {
        this.handlers.add(cancel);
      } else {
        reject(this.error);
      }
      result.then(
        (value: T): void => {
          this.handlers.delete(cancel);
          if (this.error === undefined) {
            resolve(value);
          } else {
            reject(this.error);
          }
        },
        (error: Object): void => {
          this.handlers.delete(cancel);
          reject(error);
        }
      );
    });
  }
}
