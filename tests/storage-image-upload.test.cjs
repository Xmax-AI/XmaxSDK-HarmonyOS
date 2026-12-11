const test = require('node:test');
const assert = require('node:assert/strict');
const { randomUUID } = require('node:crypto');
const { loadEts } = require('./ets-loader.cjs');

function fixture(options = {}) {
  const original = Uint8Array.of(3, 4, 5).buffer, jpeg = Uint8Array.of(255, 216, 255, 217).buffer;
  const originalSize = options.size ?? { width: 4000, height: 3000 };
  let outputSize = originalSize;
  const uploaded = [], requests = [], operations = [];
  const alpha = { OPAQUE: 1, PREMUL: 2, UNPREMUL: 3 };
  const file = { fd: 1 };
  const image = {
    AlphaType: alpha,
    PixelMapFormat: { RGBA_8888: 1 },
    DecodingDynamicRange: { SDR: 1 },
    PropertyKey: { ORIENTATION: 'Orientation' },
    createImageSource(input) {
      return {
        async release() { operations.push(['release-source', input]); },
        async getImageInfo() { return { size: input === jpeg ? outputSize : originalSize }; },
        async getImageProperty(key) {
          assert.equal(key, 'Orientation');
          if (options.orientation === undefined) throw new Error('No EXIF');
          return options.orientation;
        },
        async createPixelMap(decodeOptions) {
          operations.push(['decode', decodeOptions, input]);
          let size = decodeOptions.desiredSize;
          return {
            async getImageInfo() {
              return { size, alphaType: options.pixels ? options.alphaType ?? alpha.UNPREMUL : alpha.OPAQUE };
            },
            async rotate(degrees) {
              operations.push(['rotate', degrees]);
              if (degrees % 180 !== 0) size = { width: size.height, height: size.width };
            },
            async flip(horizontal, vertical) { operations.push(['flip', horizontal, vertical]); },
            async readPixels(area) { new Uint8Array(area.pixels).set(options.pixels); },
            async writePixels(area) { operations.push(['pixels', [...new Uint8Array(area.pixels)]]); },
            async release() { operations.push(['release-pixel-map']); }
          };
        }
      };
    },
    createImagePacker() {
      return {
        async packToData(pixelMap, settings) {
          outputSize = (await pixelMap.getImageInfo()).size;
          operations.push(['pack', settings]);
          if (options.packError) throw options.packError;
          return jpeg;
        },
        async release() { operations.push(['release-packer']); }
      };
    }
  };
  const load = loadEts({
    '@kit.ArkTS': {
      util: { generateRandomUUID: () => randomUUID() },
      uri: { URI: class {
        constructor(url) { const parsed = new URL(url); this.scheme = parsed.protocol.slice(0, -1); this.host = parsed.host; }
      } }
    },
    '@kit.CoreFileKit': { fileIo: {
      OpenMode: { READ_ONLY: 0 },
      accessSync: () => true,
      statSync: () => ({ isFile: () => true, size: original.byteLength }),
      async open(path) { operations.push(['open', path]); return file; },
      async close(handle) { operations.push(['close', handle]); }
    } },
    '@kit.ImageKit': { image },
    '@kit.MediaKit': { media: {} },
    XmaxLogger: { XmaxLogger: { info() {}, error() {} } },
    StorageManager: { StorageManager: class {
      async upload(source, objectKey, contentType, _configuration, progress) {
        uploaded.push({ source, objectKey, contentType });
        const length = typeof source === 'string' ? original.byteLength : source.byteLength;
        progress?.(length, length);
        return { url: 'https://example.invalid/image', objectKey, etag: 'test-etag' };
      }
    } }
  });
  const { XmaxStorageManager } = load('core/storage/XmaxStorageManager.ets');
  const manager = new XmaxStorageManager({}, {
    async get(path) {
      requests.push(path);
      return {
        bucket: 'test-bucket', region: 'test-region', endpoint: 'https://example.invalid', prefix: 'images/',
        credentials: { accessKeyId: 'test-id', secretAccessKey: 'test-secret', sessionToken: 'test-token' }
      };
    },
    async post(path, { url }) {
      requests.push([path, url]);
      return { safe: options.safe ?? true, url: 'https://example.invalid/checked' };
    }
  });
  return { manager, original, jpeg, uploaded, operations, requests, alpha, file, output: () => outputSize };
}

test('compressed file upload shrinks by pixel area, applies orientation and checks the uploaded JPEG', async () => {
  const f = fixture({ orientation: 'Right-top' }), progress = [];
  const uploaded = await f.manager.uploadImage('/sandbox/large.png', undefined, true, true,
    value => progress.push(value));
  const decode = f.operations.find(([operation]) => operation === 'decode')[1];
  assert.ok(decode.desiredSize.width * decode.desiredSize.height <= 1080 * 1920);
  assert.ok(Math.abs(decode.desiredSize.width / decode.desiredSize.height - 4 / 3) < 0.002);
  assert.deepEqual(f.output(), { width: decode.desiredSize.height, height: decode.desiredSize.width });
  assert.deepEqual(f.operations.find(([operation]) => operation === 'rotate'), ['rotate', 90]);
  assert.deepEqual(f.operations.find(([operation]) => operation === 'pack'), ['pack', { format: 'image/jpeg', quality: 90 }]);
  assert.equal(f.uploaded[0].source, f.jpeg);
  assert.equal(f.uploaded[0].contentType, 'image/jpeg');
  assert.match(uploaded.objectKey, /_large\.jpg$/);
  assert.equal(uploaded.url, 'https://example.invalid/checked');
  assert.deepEqual(f.requests, ['/cos/sts', ['/cos/image/check', 'https://example.invalid/image']]);
  assert.equal(progress[0].totalBytes, f.jpeg.byteLength);
  assert.equal(progress[0].fractionCompleted, 1);
  assert.deepEqual(f.operations.find(([operation]) => operation === 'close'), ['close', f.file]);
});

test('uploadImage compresses byte buffers, paths, and file objects by default', async () => {
  const f = fixture();
  const localFile = { path: '/sandbox/file.png', fd: 15 };
  await f.manager.uploadImage(f.original, 'buffer.png', 'image/png');
  await f.manager.uploadImage('/sandbox/path.png');
  await f.manager.uploadImage(localFile);

  assert.deepEqual(f.uploaded.map(entry => entry.source), [f.jpeg, f.jpeg, f.jpeg]);
  assert.deepEqual(f.uploaded.map(entry => entry.contentType), ['image/jpeg', 'image/jpeg', 'image/jpeg']);
  assert.deepEqual(f.uploaded.map(entry => entry.objectKey.split('_').at(-1)), [
    'buffer.jpg', 'path.jpg', 'file.jpg'
  ]);
  assert.deepEqual(f.requests, ['/cos/sts', '/cos/sts', '/cos/sts']);
  assert.deepEqual(f.operations.filter(([operation]) => operation === 'open'), [
    ['open', '/sandbox/path.png'], ['open', localFile.path]
  ]);
  assert.deepEqual(f.operations.filter(([operation]) => operation === 'close'), [
    ['close', f.file], ['close', f.file]
  ]);
});

test('uploadImage accepts positional safety, compression, and progress for files and bytes', async () => {
  const f = fixture();
  const progress = [];
  const onProgress = value => progress.push(value);
  const path = '/sandbox/original.png';
  const checkedFile = await f.manager.uploadImage(path, undefined, true, false, onProgress);
  const checkedBytes = await f.manager.uploadImage(f.original, 'original.png', 'image/png', true, false, onProgress);

  assert.deepEqual(f.uploaded.map(entry => entry.source), [path, f.original]);
  assert.deepEqual(f.uploaded.map(entry => entry.contentType), ['image/png', 'image/png']);
  assert.deepEqual(f.requests, [
    '/cos/sts', ['/cos/image/check', 'https://example.invalid/image'],
    '/cos/sts', ['/cos/image/check', 'https://example.invalid/image']
  ]);
  assert.equal(checkedFile.url, 'https://example.invalid/checked');
  assert.equal(checkedBytes.url, 'https://example.invalid/checked');
  assert.equal(progress.length, 2);
  for (const value of progress) {
    assert.equal(value.completedBytes, f.original.byteLength);
    assert.equal(value.totalBytes, f.original.byteLength);
    assert.equal(value.fractionCompleted, 1);
  }
  assert.equal(f.operations.some(([operation]) => operation === 'pack'), false);
});

test('compressed uploads composite transparent pixels onto white and preserve an explicit raw mode', async () => {
  for (const [rgba, alphaType] of [[[200, 80, 20, 128], 3], [[100, 40, 10, 128], 2]]) {
    const pixels = [5, 7, 9, 0, ...rgba, 20, 30, 40, 255];
    const f = fixture({ pixels, alphaType, size: { width: 3, height: 1 } });
    await f.manager.uploadImage(f.original, 'alpha.png', 'image/png');
    assert.deepEqual(f.operations.find(([operation]) => operation === 'pixels')[1],
      [255, 255, 255, 255, 227, 167, 137, 255, 20, 30, 40, 255]);
    assert.equal(f.uploaded[0].source, f.jpeg);
    await f.manager.uploadImage(f.original, 'alpha.png', 'image/png', false, false);
    assert.equal(f.uploaded[1].source, f.original);
    assert.equal(f.uploaded[1].contentType, 'image/png');
    assert.match(f.uploaded[1].objectKey, /\.png$/);
  }
});

test('progress-only uploads use JPEG by default and an unsafe result rejects', async () => {
  const f = fixture({ safe: false }), progress = [];
  const path = '/sandbox/original.png';
  await f.manager.uploadImage(f.original, 'original.png', 'image/png', value => progress.push(value));
  assert.equal(f.uploaded[0].source, f.jpeg);
  assert.equal(progress[0].completedBytes, f.jpeg.byteLength);
  await assert.rejects(f.manager.uploadImage(f.original, 'original.png', 'image/png', true, false),
    { code: 'UNSAFE_IMAGE' });
  await assert.rejects(f.manager.uploadImage(path, undefined, true, false), { code: 'UNSAFE_IMAGE' });
  assert.equal(f.uploaded[1].source, f.original);
  assert.equal(f.uploaded[2].source, path);
  assert.equal(f.requests.filter(request => Array.isArray(request)).length, 2);
});

test('an encoder failure releases the native resources and never calls storage', async () => {
  const packError = new Error('native packing failed');
  const f = fixture({ packError });
  await assert.rejects(f.manager.uploadImage('/sandbox/large.png'), { code: 'MEDIA_ERROR' });
  assert.deepEqual(f.operations.slice(-4), [
    ['release-packer'], ['release-pixel-map'], ['release-source', f.file.fd], ['close', f.file]
  ]);
  assert.deepEqual(f.requests, []);
  assert.deepEqual(f.uploaded, []);
});

test('video overloads share upload behavior for encoded bytes and a local file', async () => {
  const f = fixture(), path = '/sandbox/input.mov', progress = [];
  await f.manager.uploadVideo(f.original, 'input.mp4', 'video/mp4');
  await f.manager.uploadVideo(path, undefined, value => progress.push(value));
  assert.deepEqual(f.uploaded.map(file => [file.source, file.contentType]),
    [[f.original, 'video/mp4'], [path, 'video/quicktime']]);
  assert.equal(progress[0].fractionCompleted, 1);
});
