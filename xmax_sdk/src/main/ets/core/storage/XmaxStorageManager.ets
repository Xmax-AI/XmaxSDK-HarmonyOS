//
//  XmaxStorageManager.ets
//  XmaxSDK
//
//  Author: 翁跃庭 (Yueting Weng)
//  GitHub: https://github.com/Xmax-AI/XmaxSDK-HarmonyOS
//
//  Copyright (c) 2026 XMAX.AI PTE. LTD.
//

import { common } from '@kit.AbilityKit';
import { url } from '@kit.ArkTS';
import { fileIo, fileUri } from '@kit.CoreFileKit';
import { XmaxError, XmaxErrorCode } from '../../foundation/errors/XmaxError';
import { DownloadedFile } from '../../foundation/storage/DownloadedFile';
import { StorageManager } from '../../foundation/storage/StorageManager';
import { StorageProgressListener } from '../../foundation/storage/StorageProgressListener';
import { StoredFile } from '../../foundation/storage/StoredFile';
import { ApiServicing } from '../../service/network/ApiServicing';
import { StorageService } from '../../service/storage/StorageService';
import { StorageServicing } from '../../service/storage/StorageServicing';
import { XmaxStorageManaging } from './XmaxStorageManaging';
import {
  XmaxDownloadedFile,
  XmaxStorageProgress,
  XmaxStorageProgressListener,
  XmaxUploadedFile
} from './XmaxStorageModel';

/** A storage manager converting service results into public file models. */
export class XmaxStorageManager implements XmaxStorageManaging {

  // Storage service dependencies

  /** The service coordinating transfers, credentials, and image checks. */
  private readonly storageService: StorageServicing;

  /**
   * Creates a storage manager.
   *
   * @param context The application context for local files and platform storage services.
   * @param apiService The network service retrieving upload configuration.
   */
  constructor(
    context: common.Context,
    apiService: ApiServicing
  ) {
    // Service components
    this.storageService = new StorageService(
      apiService,
      new StorageManager(context)
    );
  }

  /** Uploads encoded image bytes. */
  uploadImage(
    data: ArrayBuffer,
    fileName: string,
    contentType: string,
    safetyCheck?: boolean,
    compression?: boolean,
    progress?: XmaxStorageProgressListener
  ): Promise<XmaxUploadedFile>;

  /** Uploads encoded image bytes using default settings and a progress handler. */
  uploadImage(
    data: ArrayBuffer,
    fileName: string,
    contentType: string,
    progress: XmaxStorageProgressListener
  ): Promise<XmaxUploadedFile>;

  /** Uploads a local image. */
  uploadImage(
    file: string | fileUri.FileUri | fileIo.File,
    contentType?: string,
    safetyCheck?: boolean,
    compression?: boolean,
    progress?: XmaxStorageProgressListener
  ): Promise<XmaxUploadedFile>;

  async uploadImage(
    source: ArrayBuffer | string | fileUri.FileUri | fileIo.File,
    fileNameOrContentType?: string,
    contentTypeOrSafetyCheck?: string | boolean,
    safetyCheckOrCompression?: boolean | XmaxStorageProgressListener,
    compressionOrProgress?: boolean | XmaxStorageProgressListener,
    progress?: XmaxStorageProgressListener
  ): Promise<XmaxUploadedFile> {
    if (source instanceof ArrayBuffer) {
      const contentType: string | undefined =
        typeof contentTypeOrSafetyCheck === 'string' ? contentTypeOrSafetyCheck : undefined;
      const listener: XmaxStorageProgressListener | undefined =
        typeof safetyCheckOrCompression === 'function' ? safetyCheckOrCompression : progress;
      return this.toUploadedFile(await this.storageService.uploadImage(
        source,
        fileNameOrContentType,
        contentType,
        safetyCheckOrCompression === true,
        compressionOrProgress !== false,
        this.progressListener(listener)
      ));
    }

    const listener: XmaxStorageProgressListener | undefined =
      typeof compressionOrProgress === 'function' ? compressionOrProgress : undefined;
    return this.toUploadedFile(await this.storageService.uploadImage(
      this.localPath(source),
      undefined,
      fileNameOrContentType,
      contentTypeOrSafetyCheck === true,
      safetyCheckOrCompression !== false,
      this.progressListener(listener)
    ));
  }

  /** Uploads encoded video bytes. */
  uploadVideo(
    data: ArrayBuffer,
    fileName: string,
    contentType: string,
    progress?: XmaxStorageProgressListener
  ): Promise<XmaxUploadedFile>;

  /** Uploads a local video. */
  uploadVideo(
    file: string | fileUri.FileUri | fileIo.File,
    contentType?: string,
    progress?: XmaxStorageProgressListener
  ): Promise<XmaxUploadedFile>;

  async uploadVideo(
    source: ArrayBuffer | string | fileUri.FileUri | fileIo.File,
    fileNameOrContentType?: string,
    contentTypeOrProgress?: string | XmaxStorageProgressListener,
    progress?: XmaxStorageProgressListener
  ): Promise<XmaxUploadedFile> {
    if (source instanceof ArrayBuffer) {
      const contentType: string | undefined =
        typeof contentTypeOrProgress === 'string' ? contentTypeOrProgress : undefined;
      return this.toUploadedFile(await this.storageService.uploadVideo(
        source,
        fileNameOrContentType,
        contentType,
        this.progressListener(progress)
      ));
    }

    const listener: XmaxStorageProgressListener | undefined =
      typeof contentTypeOrProgress === 'function' ? contentTypeOrProgress : undefined;
    return this.toUploadedFile(await this.storageService.uploadVideo(
      this.localPath(source),
      undefined,
      fileNameOrContentType,
      this.progressListener(listener)
    ));
  }

  /** Downloads a remote image and replaces the destination after completion. */
  async downloadImage(
    remoteUrl: string | url.URL,
    destination: string | fileUri.FileUri | fileIo.File,
    progress?: XmaxStorageProgressListener
  ): Promise<XmaxDownloadedFile> {
    return this.toDownloadedFile(await this.storageService.downloadImage(
      typeof remoteUrl === 'string' ? remoteUrl : remoteUrl.href,
      this.localPath(destination),
      this.progressListener(progress)
    ));
  }

  /** Downloads a remote video and replaces the destination after completion. */
  async downloadVideo(
    remoteUrl: string | url.URL,
    destination: string | fileUri.FileUri | fileIo.File,
    progress?: XmaxStorageProgressListener
  ): Promise<XmaxDownloadedFile> {
    return this.toDownloadedFile(await this.storageService.downloadVideo(
      typeof remoteUrl === 'string' ? remoteUrl : remoteUrl.href,
      this.localPath(destination),
      this.progressListener(progress)
    ));
  }

  /** Resolves a local file reference without transferring ownership of a caller's descriptor. */
  private localPath(file: string | fileUri.FileUri | fileIo.File): string {
    try {
      const path: string = typeof file === 'string' ? file : file.path;
      return path.startsWith('file://') ? new fileUri.FileUri(path).path : path;
    } catch (_) {
      throw new XmaxError(XmaxErrorCode.INVALID_CONFIGURATION, 'Expected a local file path or URI');
    }
  }

  /**
   * Converts a public progress handler into a service handler.
   *
   * @param listener The optional public progress handler.
   *
   * @returns The service progress handler, or undefined if absent.
   */
  private progressListener(
    listener?: XmaxStorageProgressListener
  ): StorageProgressListener | undefined {
    if (listener === undefined) {
      return undefined;
    }

    return (completedBytes: number, totalBytes: number): void => {
      listener(new XmaxStorageProgress(
        completedBytes,
        totalBytes
      ));
    };
  }

  /**
   * Converts a service upload result into a public file model.
   *
   * @param file The service upload result.
   *
   * @returns The public uploaded file information.
   */
  private toUploadedFile(
    file: StoredFile
  ): XmaxUploadedFile {
    return new XmaxUploadedFile(
      file.url,
      file.objectKey,
      file.etag
    );
  }

  /**
   * Converts a service download result into a public file model.
   *
   * @param file The service download result.
   *
   * @returns The public downloaded file information.
   */
  private toDownloadedFile(
    file: DownloadedFile
  ): XmaxDownloadedFile {
    return new XmaxDownloadedFile(
      file.filePath,
      file.byteCount
    );
  }
}
