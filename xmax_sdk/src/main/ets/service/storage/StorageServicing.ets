//
//  StorageServicing.ets
//  XmaxSDK
//
//  Author: 翁跃庭 (Yueting Weng)
//  GitHub: https://github.com/Xmax-AI/XmaxSDK-HarmonyOS
//
//  Copyright (c) 2026 XMAX.AI PTE. LTD.
//

import { DownloadedFile } from '../../foundation/storage/DownloadedFile';
import { StorageProgressListener } from '../../foundation/storage/StorageProgressListener';
import { StoredFile } from '../../foundation/storage/StoredFile';

/** An interface for image/video transfers and image content checks. */
export interface StorageServicing {

  /**
   * Uploads image bytes or a local file with optional compression and content checking.
   *
   * @param source Encoded image bytes or a readable path.
   * @param fileName The filename, inferred from a file path when omitted.
   * @param contentType The content MIME type, inferred from the filename when omitted.
   * @param checksSafety Whether to check the uploaded image for content safety.
   * @param compression Whether to encode the image as JPEG before uploading.
   * @param progress The upload progress callback.
   *
   * @returns The uploaded file information.
   */
  uploadImage(
    source: ArrayBuffer | string,
    fileName: string | undefined,
    contentType: string | undefined,
    checksSafety: boolean,
    compression: boolean,
    progress?: StorageProgressListener
  ): Promise<StoredFile>;

  /**
   * Uploads video bytes or a local file.
   *
   * @param source The encoded video bytes or readable path.
   * @param fileName The filename for in-memory data.
   * @param contentType The MIME type, inferred from the filename for local files when omitted.
   * @param progress The upload progress callback.
   *
   * @returns The uploaded file information.
   */
  uploadVideo(
    source: ArrayBuffer | string,
    fileName: string | undefined,
    contentType: string | undefined,
    progress?: StorageProgressListener
  ): Promise<StoredFile>;

  /**
   * Downloads an image to a local file.
   *
   * @param remoteUrl The remote image URL.
   * @param destinationPath The destination file path.
   * @param progress The download progress callback.
   *
   * @returns The downloaded file information.
   */
  downloadImage(
    remoteUrl: string,
    destinationPath: string,
    progress?: StorageProgressListener
  ): Promise<DownloadedFile>;

  /**
   * Downloads a video to a local file.
   *
   * @param remoteUrl The remote video URL.
   * @param destinationPath The destination file path.
   * @param progress The download progress callback.
   *
   * @returns The downloaded file information.
   */
  downloadVideo(
    remoteUrl: string,
    destinationPath: string,
    progress?: StorageProgressListener
  ): Promise<DownloadedFile>;
}
