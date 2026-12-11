//
//  ImageUploadEncoder.ets
//  XmaxSDK
//
//  Author: 翁跃庭 (Yueting Weng)
//  GitHub: https://github.com/Xmax-AI/XmaxSDK-HarmonyOS
//  Copyright (c) 2026 XMAX.AI PTE. LTD.
//

import { fileIo } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';
import { XmaxError, XmaxErrorCode } from '../../errors/XmaxError';

/** Maximum pixel area of an encoded image upload. */
const MAXIMUM_UPLOAD_PIXELS: number = 1080 * 1920;

/** JPEG quality used for compressed image uploads. */
const UPLOAD_JPEG_QUALITY: number = 90;

/** Prepares a bounded, orientation-correct JPEG for object storage. */
export class ImageUploadEncoder {

  /** Encodes image bytes or a local image file as JPEG. */
  async encode(
    input: ArrayBuffer | string
  ): Promise<ArrayBuffer> {
    const file: fileIo.File | undefined = typeof input === 'string' ?
      await fileIo.open(input, fileIo.OpenMode.READ_ONLY) : undefined;
    let source: image.ImageSource | undefined;
    try {
      source = file === undefined ?
        image.createImageSource(input as ArrayBuffer) : image.createImageSource(file.fd);
      return await this.encodeSource(source);
    } catch (error) {
      const message: string = error instanceof Error ? error.message : String(error);
      throw new XmaxError(XmaxErrorCode.MEDIA_ERROR, message || 'Failed to encode image for upload');
    } finally {
      try {
        await source?.release();
      } finally {
        if (file !== undefined) {
          await fileIo.close(file);
        }
      }
    }
  }

  /** Decodes at upload size, transforms the pixels, and encodes them without source metadata. */
  private async encodeSource(
    source: image.ImageSource
  ): Promise<ArrayBuffer> {
    const input: image.ImageInfo = await source.getImageInfo();
    const pixelMap: image.PixelMap = await source.createPixelMap({
      editable: true,
      desiredPixelFormat: image.PixelMapFormat.RGBA_8888,
      desiredSize: this.uploadSize(input.size),
      desiredDynamicRange: image.DecodingDynamicRange.SDR
    });

    try {
      const actual: image.Size = (await pixelMap.getImageInfo()).size;
      const target: image.Size = this.uploadSize(actual);
      if (actual.width !== target.width || actual.height !== target.height) {
        await pixelMap.scale(target.width / actual.width, target.height / actual.height);
      }
      const orientation: string = await source.getImageProperty(image.PropertyKey.ORIENTATION)
        .catch((): string => '');
      await this.orient(pixelMap, orientation);
      await this.compositeOnWhite(pixelMap);

      const packer: image.ImagePacker = image.createImagePacker();
      try {
        return await packer.packToData(pixelMap, { format: 'image/jpeg', quality: UPLOAD_JPEG_QUALITY });
      } finally {
        await packer.release();
      }
    } finally {
      await pixelMap.release();
    }
  }

  /** Fits an image within the upload pixel-area limit without upscaling. */
  private uploadSize(
    size: image.Size
  ): image.Size {
    const scale: number = Math.min(1, Math.sqrt(MAXIMUM_UPLOAD_PIXELS / (size.width * size.height)));
    return {
      width: Math.min(MAXIMUM_UPLOAD_PIXELS, Math.max(1, Math.floor(size.width * scale))),
      height: Math.min(MAXIMUM_UPLOAD_PIXELS, Math.max(1, Math.floor(size.height * scale)))
    };
  }

  /** Applies EXIF rotation and mirroring to decoded pixels. */
  private async orient(
    pixelMap: image.PixelMap,
    orientation: string
  ): Promise<void> {
    switch (orientation.trim().toLowerCase()) {
      case '2':
      case 'top-right':
        await pixelMap.flip(true, false);
        break;
      case '3':
      case 'bottom-right':
        await pixelMap.rotate(180);
        break;
      case '4':
      case 'bottom-left':
        await pixelMap.flip(false, true);
        break;
      case '5':
      case 'left-top':
        await pixelMap.flip(true, false);
        await pixelMap.rotate(270);
        break;
      case '6':
      case 'right-top':
        await pixelMap.rotate(90);
        break;
      case '7':
      case 'right-bottom':
        await pixelMap.flip(true, false);
        await pixelMap.rotate(90);
        break;
      case '8':
      case 'left-bottom':
        await pixelMap.rotate(270);
        break;
      default:
        break;
    }
  }

  /** Replaces transparency with white in the editable RGBA image. */
  private async compositeOnWhite(
    pixelMap: image.PixelMap
  ): Promise<void> {
    const info: image.ImageInfo = await pixelMap.getImageInfo();
    if (info.alphaType === image.AlphaType.OPAQUE) {
      return;
    }

    const stride: number = info.size.width * 4;
    const bytes = new Uint8Array(stride * info.size.height);
    const area: image.PositionArea = {
      pixels: bytes.buffer,
      offset: 0,
      stride,
      region: { x: 0, y: 0, size: info.size }
    };
    await pixelMap.readPixels(area);

    const isPremultiplied: boolean = info.alphaType === image.AlphaType.PREMUL;
    for (let offset: number = 0; offset < bytes.length; offset += 4) {
      const alpha: number = bytes[offset + 3];
      if (alpha === 255) {
        continue;
      }
      for (let channel: number = offset; channel < offset + 3; channel++) {
        const value: number = isPremultiplied ? bytes[channel] : Math.round(bytes[channel] * alpha / 255);
        bytes[channel] = Math.min(255, value + 255 - alpha);
      }
      bytes[offset + 3] = 255;
    }
    await pixelMap.writePixels(area);
  }
}
