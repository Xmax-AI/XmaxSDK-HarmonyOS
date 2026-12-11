const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { loadEts } = require('./ets-loader.cjs');
const { createCameraKitFixture, cameraConfiguration } = require('./camera-kit-fixture.cjs');

const standardResolutions = [[1920, 1080], [1080, 1920], [1408, 1408], [1152, 1536], [1536, 1152]];
const flashResolutions = [[704, 1280], [1280, 704], [960, 960], [1024, 768], [768, 1024]];

function fixture(stubs = {}, globals = {}) {
  const load = loadEts({
    '@ohos.systemDateTime': { default: { TimeType: { ACTIVE: 0 }, getUptime: () => 0 } },
    '@kit.ArkUI': { UIUtils: { getTarget: value => value } },
    XmaxLogger: { XmaxLogger: { configure() {}, debug() {}, error() {} } },
    ...stubs
  }, globals);
  const { RealtimeModel: Model, RealtimeModels: Models } = load('service/realtime/RealtimeModel.ets');
  const { MediaService } = load('service/media/MediaService.ets');
  const { ImageSize: Size } = load('service/media/ImageSize.ets');
  const { RealtimeVideoFormat: Format } = load('service/realtime/RealtimeVideoFormat.ets');
  return { load, Model, Models, MediaService, Size, Format };
}

test('model definitions expose the X2.0 defaults and the shared iOS camera profiles', () => {
  const f = fixture();
  for (const [name, buckets, minimum, maximum, width, height] of [
    [f.Model.X2_0, [], 600000, 1280000, 832, 1472],
    [f.Model.X2_1, standardResolutions, 200000, 2100000, 1080, 1920],
    [f.Model.X2_1_FLASH, flashResolutions, 200000, 960 * 960, 704, 1280],
    [f.Model.X2_2, standardResolutions, 200000, 2100000, 1080, 1920],
    [f.Model.X2_2_FLASH, flashResolutions, 200000, 960 * 960, 704, 1280]
  ]) {
    const model = f.Models.realtime(name);
    assert.equal(model.name, name);
    assert.equal(model.minimumInputPixels, minimum);
    assert.equal(model.maximumInputPixels, maximum);
    assert.equal(model.inputSizeAlignment, 32);
    assert.equal(model.defaultFrameRate, 30);
    assert.deepEqual(model.defaultCameraVideoFormat, new f.Format(width, height, 30));
    assert.deepEqual(model.resolutionBuckets.map(size => [size.width, size.height]), buckets);
    model.resolutionBuckets.splice(0);
    assert.deepEqual(model.resolutionBuckets.map(size => [size.width, size.height]), buckets);
    assert.equal(model.supportedMediaSources, undefined);
  }
  assert.deepEqual(Object.values(f.Model), ['x2.0', 'x2.1', 'x2.1-flash', 'x2.2', 'x2.2-flash']);
  for (const name of ['unknown-model', 'x2.0-pro', 'x2.0-sla', 'x2.0-SLA', 'x2.2-sla']) {
    assert.throws(() => f.Models.realtime(name), { code: 'INVALID_CONFIGURATION' });
  }
});

test('realtime configuration separates the requested model ID from its local media model', () => {
  const f = fixture();
  const { getRequestedRealtimeModelId, RealtimeConfiguration } = f.load('core/realtime/RealtimeConfiguration.ets');
  for (const model of Object.values(f.Model)) {
    const configuration = new RealtimeConfiguration(model);
    assert.equal(configuration.model, model);
    assert.equal(getRequestedRealtimeModelId(configuration), model);
  }
  const custom = new RealtimeConfiguration('service/model-experiment', false);
  assert.equal(custom.model, f.Model.X2_2);
  assert.equal(getRequestedRealtimeModelId(custom), 'service/model-experiment');
  assert.equal('requestedModelId' in custom, false);
  assert.equal(custom.isAdaptiveQualityEnabled, false);
  assert.throws(() => new RealtimeConfiguration(' \t\n'), { code: 'INVALID_CONFIGURATION' });
});

test('model display names are independent of the server identifiers', () => {
  const f = fixture();
  for (const [name, displayName] of [
    [f.Model.X2_0, 'X2.0'], [f.Model.X2_1, 'X2.1'], [f.Model.X2_1_FLASH, 'X2.1-Flash'],
    [f.Model.X2_2, 'X2.2'], [f.Model.X2_2_FLASH, 'X2.2-Flash']
  ]) {
    const model = f.Models.realtime(name);
    assert.equal(model.displayName, displayName);
    assert.equal(model.name, name);
  }
});

test('realtime managers and storage use the configured production environment without early key validation', () => {
  const services = [];
  const f = fixture({
    ApiService: { ApiService: class {
      constructor(apiKey, baseURL) { this.apiKey = apiKey; this.baseURL = baseURL; services.push(this); }
    } },
    XmaxRealtimeManager: { XmaxRealtimeManager: class {
      constructor(context, configuration, apiService) { this.configuration = configuration; this.apiService = apiService; }
    } },
    XmaxStorageManager: { XmaxStorageManager: class {
      constructor(context, apiService) { this.apiService = apiService; }
    } }
  });
  const { XmaxClient } = f.load('core/XmaxClient.ets');
  const { XmaxConfiguration } = f.load('core/XmaxConfiguration.ets');
  const { XmaxEnvironment, apiBaseURL } = f.load('core/XmaxEnvironment.ets');
  const { RealtimeConfiguration } = f.load('core/realtime/RealtimeConfiguration.ets');
  const context = { getApplicationContext() { return this; } };
  for (const environment of Object.values(XmaxEnvironment)) {
    const client = new XmaxClient(new XmaxConfiguration('test-only', environment), context);
    const storage = client.createStorageManager();
    const create = name => client.createRealtimeManager(new RealtimeConfiguration(name));
    const normal = create(f.Model.X2_0);
    const x21 = create(f.Model.X2_1);
    assert.equal(x21.apiService.baseURL, apiBaseURL(environment));
    assert.equal(x21.apiService.apiKey, 'test-only');
    assert.equal(x21.apiService, storage.apiService);
    assert.equal(normal.apiService, storage.apiService);
    assert.equal(storage.apiService.baseURL, apiBaseURL(environment));
    assert.equal(client.createStorageManager().apiService, storage.apiService);
  }
  const emptyKeyClient = new XmaxClient(new XmaxConfiguration(''), context);
  assert.doesNotThrow(() => emptyKeyClient.createRealtimeManager(
    new RealtimeConfiguration(f.Model.X2_1)));
  assert.equal(services.at(-1).apiKey, '');
});

test('X2.1 camera input accepts exactly the five iOS resolutions without rounding or resizing', () => {
  const f = fixture(), service = new f.MediaService(f.Model.X2_1);
  for (const [width, height] of standardResolutions) {
    const size = new f.Size(width, height);
    assert.deepEqual(service.resolveMediaSize(size, 'camera'), size);
    assert.deepEqual(service.resolveGenerationSize(size), size);
    assert.deepEqual(service.resolveTargetSize(size, size), size);
  }
  for (const [width, height] of [[832, 1472], [1024, 1920], [1920, 1024], [512, 960], [2048, 3840],
    [1120, 1120], [1024, 1919.9], [1023.9, 1920], [0, 1920], [NaN, 1920], [Infinity, 1920]]) {
    assert.throws(() => service.resolveMediaSize(new f.Size(width, height), 'camera'), { code: 'INVALID_CONFIGURATION' });
  }
  assert.throws(() => service.resolveMediaSize(new f.Size(1024, 1920), 'camera'), error => {
    assert.match(error.message, /x2.1/);
    assert.match(error.message, /1920×1080, 1080×1920, 1408×1408, 1152×1536, 1536×1152/);
    return true;
  });
});

test('generation canvases without fixed buckets respect pixel bounds, alignment and extreme aspect ratios', () => {
  const f = fixture();
  const sizes = [[799, 751], [1130, 1130], [1445, 1445], [1024, 1920], [1920, 1024], [832, 1472], [1472, 832],
    [3840, 2160], [1, 100000], [100000, 1], [1, 1], [32, 32], [640, 480]];
  for (const name of Object.values(f.Model)) {
    const service = new f.MediaService(name), model = f.Models.realtime(service.model);
    if (model.resolutionBuckets.length > 0) continue;
    for (const [width, height] of sizes) {
      const result = service.resolveGenerationSize(new f.Size(width, height));
      const pixels = result.width * result.height;
      assert.ok(pixels >= model.minimumInputPixels && pixels <= model.maximumInputPixels,
        `${name}: ${width}x${height} resolved to ${JSON.stringify(result)}`);
      assert.equal(result.width % 32, 0);
      assert.equal(result.height % 32, 0);
      assert.deepEqual(service.resolveGenerationSize(result), result);
    }
  }
  const x2 = new f.MediaService();
  assert.equal(x2.model, f.Model.X2_0);
  assert.deepEqual(x2.resolveGenerationSize(new f.Size(799, 751)), new f.Size(800, 768));
  assert.deepEqual(x2.resolveGenerationSize(new f.Size(1130, 1130)), new f.Size(1120, 1120));
  const pro = new f.MediaService(f.Model.X2_1);
  assert.deepEqual(pro.resolveGenerationSize(new f.Size(1024, 1920)), new f.Size(1080, 1920));
  assert.deepEqual(x2.resolveGenerationSize(new f.Size(1024, 1920)), new f.Size(800, 1536));
  assert.throws(() => x2.resolveGenerationSize(new f.Size(1e308, 1e308)), { code: 'INVALID_CONFIGURATION' });
});

test('the public media-service factory accepts a model and defaults to x2.0', () => {
  const f = fixture({
    ApiService: { ApiService: class {} }, XmaxRealtimeManager: {}, XmaxStorageManager: {}
  });
  const { XmaxClient } = f.load('core/XmaxClient.ets');
  const client = new XmaxClient({ apiKey: 'test-only', loggerOptions: 0 });
  assert.equal(client.createMediaService().model, f.Model.X2_1);
  const service = client.createMediaService(f.Model.X2_1);
  assert.deepEqual(service.resolveGenerationSize(new f.Size(1024, 1920)), new f.Size(1080, 1920));
});

function mediaFixture(imageSize = [1080, 1920], videoSize = [1920, 1080]) {
  const calls = [], intervals = new Map();
  const cameraKit = createCameraKitFixture(calls);
  const f = fixture({
    '@kit.CameraKit': cameraKit.kit,
    CameraFrameOutput: cameraKit.frameOutput,
    '@kit.CoreFileKit': { fileIo: {
      OpenMode: { READ_ONLY: 0 }, openSync: () => ({ fd: 1 }),
      statSync: () => ({ size: 100 }), closeSync() {}
    } },
    '@kit.MediaKit': { media: { async createAVMetadataExtractor() {
      return { async fetchMetadata() { return { videoWidth: String(videoSize[0]), videoHeight: String(videoSize[1]),
        videoOrientation: '90', duration: '1000', hasAudio: 'false' }; }, async release() {} };
    } } },
    PermissionManager: { PermissionManager: class { async ensureCameraPermission() {} } },
    ImageManager: { ImageManager: class { async decodeFile() {
      return { width: imageSize[0], height: imageSize[1], async release() {}, async makeVideoFrameData(width, height) {
        calls.push(['image', width, height]);
        return { width, height, pixelFormat: 'RGBA', bytesPerRow: width * 4,
          data: new ArrayBuffer(width * height * 4) };
      } };
    } } },
    VideoSourceController: { VideoSourceController: class {
      configure(...args) { calls.push(['video', ...args]); } start() {} async stop() {}
    } },
    AudioSourceController: { AudioSourceController: class { stop() {} } },
    AudioManager: { AudioManager: class { setPlaybackEnabled() {} async stop() {} } },
    MediaTimeline: { MediaTimeline: class { static currentTimestampUs() { return 0; } } }
  }, {
    setInterval: (callback, milliseconds) => { intervals.set(1, { callback, milliseconds }); return 1; },
    clearInterval: id => intervals.delete(id)
  });
  const { MediaController } = f.load('media/MediaController.ets');
  const rtc = {
    async initialize() {}, async destroy() {}, useExternalVideoSource() {},
    configureLocalVideoMirror() {}, renderLibraryName: () => 'rtc', unbindLocalVideo() {}
  };
  return { ...f, calls, intervals, createMedia(model) {
    return new MediaController({}, rtc, { setVideoEncoderConfig() {}, pushLocalVideoFrame() {} },
      error => { throw error; }, new f.MediaService(model));
  } };
}

for (const [width, height] of standardResolutions) {
  test(`X2.1 camera captures ${width}x${height} and preserves it across camera switching`, async () => {
    const f = mediaFixture(), media = f.createMedia(f.Model.X2_1);
    const format = new f.Format(width, height, 30, 100, 6000, 'MaintainQuality');
    const local = await media.createLocalCameraStream(format, cameraConfiguration(f.load));
    try {
      assert.deepEqual(local.videoTrack.videoFormat, format);
      assert.deepEqual(f.calls.find(call => call[0] === 'camera'), ['camera', width, height, 30]);
      const switched = await media.switchCamera(media.cameraToggleTarget());
      assert.equal(switched.videoTrack, local.videoTrack);
      assert.deepEqual(switched.videoTrack.videoFormat, format);
      assert.equal(switched.videoTrack.position, 'back');
    } finally {
      await media.stopLocalStream();
    }
    assert.equal(media.currentTrack, null);
  });
}

for (const name of ['x2.0', 'x2.1']) {
  test(`shared ${name} rules reach camera capture, image frames and rotated video playback`, async () => {
    const f = mediaFixture(), media = f.createMedia(name);
    const model = f.Models.realtime(name), service = new f.MediaService(name);
    const expected = service.resolveMediaSize(new f.Size(1080, 1920), 'camera');
    const camera = await media.createLocalCameraStream(new f.Format(1080, 1920, 25), cameraConfiguration(f.load));
    assert.deepEqual(camera.videoTrack.videoFormat, new f.Format(expected.width, expected.height, 25));
    assert.deepEqual(f.calls.find(call => call[0] === 'camera'), ['camera', expected.width, expected.height, 30]);
    await media.stopLocalStream();
    for (const source of ['Image', 'Video']) {
      for (const fps of [undefined, 20]) {
        const stream = await media[`createLocal${source}Stream`]('source',
          fps === undefined ? undefined : new f.Format(1080, 1920, fps));
        assert.deepEqual(stream.videoTrack.videoFormat,
          new f.Format(expected.width, expected.height, fps ?? model.defaultFrameRate));
        if (source === 'Image') {
          assert.equal(f.intervals.get(1).milliseconds, 1000 / (fps ?? model.defaultFrameRate));
          assert.deepEqual(f.calls.at(-1), ['image', expected.width, expected.height]);
        } else {
          assert.deepEqual(f.calls.at(-1), ['video', 'source', 90, expected.width, expected.height,
            fps ?? model.defaultFrameRate, true]);
        }
        await media.stopLocalStream();
        assert.equal(f.intervals.size, 0);
      }
    }
    assert.equal(media.currentTrack, null);
  });
}

test('X2.1 rejects unsupported camera input before capture but accepts non-bucket image/video formats', async () => {
  const calls = [];
  const kit = createCameraKitFixture(calls);
  const f = fixture({
    '@kit.CameraKit': kit.kit, CameraFrameOutput: kit.frameOutput,
    PermissionManager: { PermissionManager: class { async ensureCameraPermission() { calls.push('permission'); } } }
  });
  const { CameraController } = f.load('media/camera/CameraController.ets');
  const camera = new CameraController({}, {}, {}, new f.MediaService(f.Model.X2_1));
  await assert.rejects(camera.createLocalCameraStream(new f.Format(1024, 1920, 30), cameraConfiguration(f.load)),
    { code: 'INVALID_CONFIGURATION' });
  assert.deepEqual(calls, []);
  assert.equal(camera.currentTrack, null);
  for (const source of ['Image', 'Video']) {
    const mf = mediaFixture(), media = mf.createMedia('x2.1');
    const stream = await media[`createLocal${source}Stream`]('source', new mf.Format(1920, 1024, 30));
    assert.deepEqual(stream.videoTrack.videoFormat, new mf.Format(1920, 1024, 30));
    assert.equal(media.usesContainPadding, true);
    await media.stopLocalStream();
    assert.equal(media.currentTrack, null);
    assert.equal(media.usesContainPadding, false);
    assert.equal(mf.intervals.size, 0);
  }
});

test('XLab lists supported models and migrates persisted legacy model selections', () => {
  const f = fixture();
  let selected;
  const load = loadEts({ '@xmax/sdk': { RealtimeModel: f.Model, RealtimeModels: f.Models } }, {
    AppStorage: { get: () => selected, set: (_key, value) => { selected = value; } },
    PersistentStorage: { persistProp: (_key, value) => { selected ??= value; } }
  });
  const { XLabModelSelection: selection } = load(path.resolve(__dirname,
    '../examples/XLab/entry/src/main/ets/modules/xlrealtime/config/XLabModelSelection.ets'));
  const ids = ['x2.0', 'x2.1', 'x2.1-flash', 'x2.2', 'x2.2-flash'];
  assert.deepEqual(selection.OPTIONS.map(option => option.model), ids);
  assert.deepEqual(selection.OPTIONS.map(option => option.displayName), ['X2.0', 'X2.1', 'X2.1-Flash', 'X2.2', 'X2.2-Flash']);
  for (const id of ids) {
    selected = id;
    selection.initialize();
    assert.equal(selection.current(), id);
  }
  for (const [saved, expected] of [
    ['x2.0-pro', 'x2.1'], ['x2.0-sla', 'x2.1'], ['x2.0-SLA', 'x2.1'], ['x2.2-sla', 'x2.2'],
    ['unknown', 'x2.0'], [undefined, 'x2.0']
  ]) {
    selected = saved;
    selection.initialize();
    assert.equal(selected, expected);
    assert.equal(selection.current(), expected);
  }
});

test('XLab lists the display name and distinct model ID for each model', () => {
  const source = fs.readFileSync(path.resolve(__dirname,
    '../examples/XLab/entry/src/main/ets/pages/Index.ets'), 'utf8');
  assert.match(source, /Text\(option\.displayName\)/);
  assert.match(source, /if \(option\.displayName !== option\.model\) \{\s*Text\(option\.model\)/);
  assert.match(source, /label: this\.text\('latest_model'\), value: XLabModelSelection\.OPTIONS\[XLabModelSelection\.OPTIONS\.length - 1\]\.displayName/);
  assert.doesNotMatch(source, /\.model\.toUpperCase\(\)/);
});

for (const name of ['x2.0', 'x2.1']) {
  test(`${name} camera/image/video resolved formats preserve upload encoding settings`, async () => {
    const f = mediaFixture(), media = f.createMedia(name);
    const expected = new f.MediaService(name).resolveMediaSize(new f.Size(1080, 1920), 'camera');
    const requested = new f.Format(1080, 1920, 30, 1500, 6000, 'MaintainQuality');
    for (const source of ['Camera', 'Image', 'Video']) {
      const stream = source === 'Camera' ? await media.createLocalCameraStream(requested, cameraConfiguration(f.load)) :
        await media[`createLocal${source}Stream`]('source', requested);
      assert.deepEqual(stream.videoTrack.videoFormat,
        new f.Format(expected.width, expected.height, 30, 1500, 6000, 'MaintainQuality'));
      await media.stopLocalStream();
    }
  });
}

test('X2.1 automatically prepares non-bucket photographs and rotated videos without forcing a generation crop', async () => {
  for (const [width, height, expectedWidth, expectedHeight] of [[1080, 1920, 1080, 1920],
    [3840, 2160, 1920, 1080], [320, 180, 320, 180], [1001, 1000, 1000, 1000]]) {
    const f = mediaFixture([width, height], [height, width]), media = f.createMedia('x2.1');
    for (const source of ['Image', 'Video']) {
      const stream = await media[`createLocal${source}Stream`]('source');
      assert.deepEqual(stream.videoTrack.videoFormat, new f.Format(expectedWidth, expectedHeight, 30));
      assert.equal(media.usesContainPadding, true);
      if (source === 'Image') assert.deepEqual(f.calls.at(-1), ['image', expectedWidth, expectedHeight]);
      else assert.deepEqual(f.calls.at(-1), ['video', 'source', 90, expectedWidth, expectedHeight, 30, true]);
      await media.stopLocalStream();
      assert.equal(media.usesContainPadding, false);
    }
  }
});
