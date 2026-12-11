//
//  StorageDownload.ets
//  XmaxSDK
//
//  Copyright (c) 2026 XMAX.AI PTE. LTD.
//

import { fileIo } from '@kit.CoreFileKit';
import { http } from '@kit.NetworkKit';
import { XmaxError, XmaxErrorCode } from '../errors/XmaxError';
import { DownloadedFile } from './DownloadedFile';
import { StorageProgressListener } from './StorageProgressListener';

const DOWNLOAD_TIMEOUT_MS: number = 15000;
const activeDownloads: Set<string> = new Set<string>();

/** Streams a file to private staging and replaces the destination after a complete download. */
export async function downloadFile(
  remoteUrl: string,
  destinationPath: string,
  progress?: StorageProgressListener
): Promise<DownloadedFile> {
  let activePath: string | undefined;
  let stagingDirectory: string | undefined;
  let stagingPath: string | undefined;
  let openFile: fileIo.File | undefined;

  try {
    const separator: number = destinationPath.lastIndexOf('/');
    const name: string = destinationPath.slice(separator + 1);
    if (name.length === 0 || name === '.' || name === '..' || destinationPath.includes('\0')) {
      throw new XmaxError(XmaxErrorCode.INVALID_CONFIGURATION, 'Download destination must be a file path');
    }
    const parent: string = separator < 0 ? '.' : destinationPath.slice(0, separator) || '/';
    if (!fileIo.accessSync(parent)) {
      fileIo.mkdirSync(parent, true);
    }
    const directory: string = resolveDirectory(parent);
    const directoryPrefix: string = directory.endsWith('/') ? directory : `${directory}/`;
    const target: string = directoryPrefix + name;
    if (activeDownloads.has(target)) {
      throw new XmaxError(XmaxErrorCode.INVALID_CONFIGURATION, 'Another download is writing to this destination');
    }
    activeDownloads.add(target);
    activePath = target;

    stagingDirectory = fileIo.mkdtempSync(directoryPrefix + '.xmax-download-');
    stagingPath = stagingDirectory + '/data';
    const file: fileIo.File = fileIo.openSync(stagingPath, fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY);
    openFile = file;
    const completed: number = await streamDownload(remoteUrl, file.fd, progress);
    fileIo.closeSync(file);
    openFile = undefined;

    // Staging lives on the destination filesystem so a single rename can replace the file.
    fileIo.renameSync(stagingPath, target);
    stagingPath = undefined;
    reportProgress(progress, completed, completed);
    return new DownloadedFile(destinationPath, completed);
  } catch (error) {
    if (error instanceof XmaxError) {
      throw error;
    }
    const message: string = error instanceof Error ? error.message : String(error);
    throw new XmaxError(XmaxErrorCode.DOWNLOAD_ERROR, message || 'Storage download failed');
  } finally {
    if (openFile !== undefined) {
      try {
        fileIo.closeSync(openFile);
      } catch (_) {
        // Retain the transfer error.
      }
    }
    if (stagingPath !== undefined) {
      try {
        fileIo.unlinkSync(stagingPath);
      } catch (_) {
        // Staging may have failed before creating the file.
      }
    }
    if (stagingDirectory !== undefined) {
      try {
        fileIo.rmdirSync(stagingDirectory);
      } catch (_) {
        // Cleanup must not mask the transfer result.
      }
    }
    if (activePath !== undefined) {
      activeDownloads.delete(activePath);
    }
  }
}

/** Resolves aliases of the parent before locking or replacing a directory entry. */
function resolveDirectory(path: string): string {
  const directory: fileIo.File = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY | fileIo.OpenMode.DIR);
  try {
    return directory.path;
  } finally {
    fileIo.closeSync(directory);
  }
}

/** Receives the response body in chunks and resolves with the verified byte count. */
async function streamDownload(
  url: string,
  fd: number,
  progress?: StorageProgressListener
): Promise<number> {
  const request: http.HttpRequest = http.createHttp();
  let timeout: number = -1;
  let settled: boolean = false;
  let completed: number = 0;
  let total: number = -1;

  try {
    return await new Promise<number>((resolve, reject) => {
      const fail = (error: Object): void => {
        settled = true;
        reject(error);
      };
      const refreshTimeout = (): void => {
        clearTimeout(timeout);
        timeout = setTimeout((): void => {
          fail(new XmaxError(XmaxErrorCode.DOWNLOAD_ERROR, 'Storage download timed out'));
        }, DOWNLOAD_TIMEOUT_MS);
      };

      request.on('headersReceive', (headers: Object): void => {
        if (!settled) {
          refreshTimeout();
          total = contentLength(headers);
        }
      });
      request.on('dataReceive', (chunk: ArrayBuffer): void => {
        if (settled) {
          return;
        }
        try {
          writeChunk(fd, chunk);
          completed += chunk.byteLength;
          refreshTimeout();
          reportProgress(progress, completed, total);
        } catch (error) {
          fail(error);
        }
      });

      const headers: Record<string, string> = { 'Accept-Encoding': 'identity' };
      refreshTimeout();
      request.requestInStream(url, {
        method: http.RequestMethod.GET,
        header: headers,
        usingCache: false,
        connectTimeout: DOWNLOAD_TIMEOUT_MS,
        // The platform timeout covers the entire transfer. Use the idle deadline instead.
        readTimeout: 0
      }, (error, status: number): void => {
        if (settled) {
          return;
        }
        if (error) {
          fail(error);
        } else if (status < 200 || status >= 300) {
          fail(new XmaxError(
            XmaxErrorCode.DOWNLOAD_ERROR,
            `Storage download failed with HTTP ${status}`,
            undefined,
            status
          ));
        } else if (total >= 0 && total !== completed) {
          fail(new XmaxError(
            XmaxErrorCode.DOWNLOAD_ERROR,
            `Storage download was incomplete: expected ${total} bytes, received ${completed}`
          ));
        } else {
          settled = true;
          resolve(completed);
        }
      });
    });
  } finally {
    settled = true;
    clearTimeout(timeout);
    try {
      request.destroy();
    } catch (_) {
      // Retain the transfer result.
    }
  }
}

/** Returns the usable body length, or -1 for an indeterminate length. */
function contentLength(headers: Object): number {
  const fields: Record<string, Object> = headers as Record<string, Object>;
  let length: number = -1;
  for (const name of Object.keys(fields)) {
    const key: string = name.toLowerCase();
    const value: Object = fields[name];
    // Platform headers can retain fields from redirects. Decoded bodies can also differ in size.
    if (key === 'location' || key === 'transfer-encoding' ||
      (key === 'content-encoding' && String(value).trim().toLowerCase() !== 'identity')) {
      return -1;
    }
    if (key === 'content-length') {
      const text: string = String(value).trim();
      if (/^\d+$/.test(text) && Number.isSafeInteger(Number(text))) {
        length = Number(text);
      }
    }
  }
  return length;
}

/** Completes a partial write before accepting another chunk. */
function writeChunk(fd: number, chunk: ArrayBuffer): void {
  let remaining: ArrayBuffer = chunk;
  while (remaining.byteLength > 0) {
    const written: number = fileIo.writeSync(fd, remaining);
    if (written <= 0) {
      throw new XmaxError(XmaxErrorCode.DOWNLOAD_ERROR, 'Could not write the downloaded data');
    }
    if (written === remaining.byteLength) {
      return;
    }
    remaining = remaining.slice(written);
  }
}

/** Progress callbacks cannot interrupt the transfer. */
function reportProgress(progress: StorageProgressListener | undefined, completed: number, total: number): void {
  try {
    progress?.(completed, total);
  } catch (_) {
    // Progress observers do not own the download.
  }
}
