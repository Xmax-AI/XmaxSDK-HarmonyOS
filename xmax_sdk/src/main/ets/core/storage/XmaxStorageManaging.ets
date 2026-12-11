//
//  XmaxStorageManaging.ets
//  XmaxSDK
//
//  Author: 翁跃庭 (Yueting Weng)
//  GitHub: https://github.com/Xmax-AI/XmaxSDK-HarmonyOS
//
//  Copyright (c) 2026 XMAX.AI PTE. LTD.
//

import { url } from '@kit.ArkTS';
import { fileIo, fileUri } from '@kit.CoreFileKit';
import { XmaxDownloadedFile, XmaxStorageProgressListener, XmaxUploadedFile } from './XmaxStorageModel';

/**
 * Transfers media files. Image uploads default to JPEG quality 90 with EXIF orientation applied,
 * transparency composited onto white, and a pixel area limit of 1080 × 1920.
 */
export interface XmaxStorageManaging {

  /**
   * Uploads encoded image bytes.
   *
   * @param data The encoded image bytes.
   * @param fileName The file name, including its extension.
   * @param contentType The image MIME type.
   * @param safetyCheck Whether to check the uploaded image. Defaults to false.
   * @param compression Whether to resize and encode as JPEG. Defaults to true.
   * @param progress The optional transfer progress handler.
   */
  uploadImage(
    data: ArrayBuffer,
    fileName: string,
    contentType: string,
    safetyCheck?: boolean,
    compression?: boolean,
    progress?: XmaxStorageProgressListener
  ): Promise<XmaxUploadedFile>;

  /** Uploads encoded image bytes with default image preparation and a progress handler. */
  uploadImage(
    data: ArrayBuffer,
    fileName: string,
    contentType: string,
    progress: XmaxStorageProgressListener
  ): Promise<XmaxUploadedFile>;

  /**
   * Uploads a local image.
   *
   * @param file The file, file URI, or local path to read.
   * @param contentType The image MIME type. Defaults to the type inferred from the filename.
   * @param safetyCheck Whether to check the uploaded image. Defaults to false.
   * @param compression Whether to resize and encode as JPEG. Defaults to true.
   * @param progress The optional transfer progress handler.
   */
  uploadImage(
    file: string | fileUri.FileUri | fileIo.File,
    contentType?: string,
    safetyCheck?: boolean,
    compression?: boolean,
    progress?: XmaxStorageProgressListener
  ): Promise<XmaxUploadedFile>;

  /** Uploads encoded video bytes with the given filename and MIME type. */
  uploadVideo(
    data: ArrayBuffer,
    fileName: string,
    contentType: string,
    progress?: XmaxStorageProgressListener
  ): Promise<XmaxUploadedFile>;

  /** Uploads a local video, inferring its MIME type from the filename when omitted. */
  uploadVideo(
    file: string | fileUri.FileUri | fileIo.File,
    contentType?: string,
    progress?: XmaxStorageProgressListener
  ): Promise<XmaxUploadedFile>;

  /**
   * Downloads an image from an HTTP or HTTPS URL.
   *
   * The destination is replaced after the transfer completes. Progress reports transferred
   * bytes and the total when known.
   */
  downloadImage(
    remoteUrl: string | url.URL,
    destination: string | fileUri.FileUri | fileIo.File,
    progress?: XmaxStorageProgressListener
  ): Promise<XmaxDownloadedFile>;

  /** Downloads a video with the same file replacement and progress contract as downloadImage. */
  downloadVideo(
    remoteUrl: string | url.URL,
    destination: string | fileUri.FileUri | fileIo.File,
    progress?: XmaxStorageProgressListener
  ): Promise<XmaxDownloadedFile>;
}
