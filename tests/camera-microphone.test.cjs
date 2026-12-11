const test = require('node:test');
const assert = require('node:assert/strict');
const { loadEts } = require('./ets-loader.cjs');
const { createCameraKitFixture, cameraConfiguration } = require('./camera-kit-fixture.cjs');

function fixture(audioKit) {
  const events = [], cameraCalls = [], kit = createCameraKitFixture(cameraCalls);
  const controls = { denied: false, startFailure: null, stopFailure: null };
  let XmaxError, Code;
  const load = loadEts({
    '@ohos.systemDateTime': { default: { TimeType: { ACTIVE: 0 }, getUptime: () => 0 } },
    '@kit.ArkUI': { UIUtils: { getTarget: value => value } },
    '@kit.AudioKit': audioKit,
    '@kit.CameraKit': kit.kit, CameraFrameOutput: kit.frameOutput,
    PermissionManager: { PermissionManager: class {
      async ensureCameraPermission() { events.push('camera-permission'); }
      async ensureMicrophonePermission() {
        events.push('microphone-permission');
        if (controls.denied) throw new XmaxError(Code.MICROPHONE_PERMISSION_DENIED, 'denied');
      }
    } },
    VideoController: { VideoController: class { hasAudio = true; } },
    ImageController: { ImageController: class {} },
    InteractionController: { InteractionController: class {} },
    XmaxLogger: { XmaxLogger: { info() {}, debug() {}, error() {} } }
  });
  ({ XmaxError, XmaxErrorCode: Code } = load('foundation/errors/XmaxError.ets'));
  const { MediaController } = load('media/MediaController.ets');
  const { RealtimeVideoFormat: Format } = load('service/realtime/RealtimeVideoFormat.ets');
  const rtc = {
    async initialize() {}, async destroy() { events.push('destroy'); },
    useExternalVideoSource() {}, configureLocalVideoMirror() {},
    renderLibraryName() { return 'rtc'; }, unbindLocalVideo() {},
    startMicrophoneCapture() { events.push('start-microphone'); if (controls.startFailure) throw controls.startFailure; },
    stopMicrophoneCapture() { events.push('stop-microphone'); if (controls.stopFailure) throw controls.stopFailure; },
    startExternalAudioSource() { events.push('start-external'); },
    stopExternalAudioSource() { events.push('stop-external'); }
  };
  const audioFrames = [];
  const media = new MediaController({}, rtc, {
    setVideoEncoderConfig() {}, pushLocalVideoFrame() {}, pushLocalAudioFrame(frame) { audioFrames.push(frame); }
  }, () => {});
  return { load, media, events, cameraCalls, controls, XmaxError, Code, audioFrames,
    create: enabled => media.createLocalCameraStream(new Format(1024, 1920, 30), cameraConfiguration(load, 'front', enabled)) };
}

test('camera microphone defaults off and creates no permission or capture side effects', async () => {
  const f = fixture();
  await f.create();
  assert.equal(f.media.hasAudio, false);
  await f.media.startMicrophoneCapture();
  await f.media.stopMicrophoneCapture();
  await f.media.stopLocalStream();
  assert.deepEqual(f.events, ['camera-permission', 'destroy']);
});

test('selected microphone IDs use AudioKit input, verify the route, and restore capture on failure', async () => {
  const usb = { id: 41, name: 'USB microphone', deviceType: 22 };
  const bluetooth = { id: 42, name: 'Bluetooth microphone', deviceType: 7 };
  const defaultDevice = { id: 0, name: '', deviceType: 0 };
  let selected = defaultDevice;
  const captures = [];
  const session = {
    getAvailableDevices(usage) {
      assert.equal(usage, 2);
      return [usb, bluetooth];
    },
    getSelectedMediaInputDevice() { return selected; },
    async selectMediaInputDevice(device) { selected = device; },
    async clearSelectedMediaInputDevice() { selected = defaultDevice; }
  };
  const f = fixture({ audio: {
    DeviceUsage: { MEDIA_INPUT_DEVICES: 2 }, DeviceType: { INVALID: 0 },
    AudioSamplingRate: { SAMPLE_RATE_48000: 48000 }, AudioChannel: { CHANNEL_1: 1 },
    AudioSampleFormat: { SAMPLE_FORMAT_S16LE: 1 }, AudioEncodingType: { ENCODING_TYPE_RAW: 0 },
    SourceType: { SOURCE_TYPE_MIC: 0 }, AudioState: { STATE_RUNNING: 2 },
    getAudioManager: () => ({ getSessionManager: () => session }),
    async createAudioCapturer(options) {
      assert.equal(options.streamInfo.samplingRate, 48000);
      const capture = {
        handlers: new Map(), state: 1,
        on(event, listener) { this.handlers.set(event, listener); },
        async start() { this.state = 2; },
        async stop() { this.state = 3; },
        async release() { this.state = 4; },
        // The Bluetooth selection is declined by the system for this scenario.
        getCurrentInputDevices() { return [selected === bluetooth ? defaultDevice : selected]; }
      };
      captures.push(capture);
      return capture;
    }
  } });
  const { MediaDevices } = f.load('foundation/media/MediaDevices.ets');
  const devices = await MediaDevices.listMicrophoneDevices();
  assert.deepEqual(devices.map(device => device.id), ['41', '42']);
  const stream = await f.create(true);
  await f.media.switchMicrophone(devices[0].id);
  assert.equal(captures.length, 0);
  assert.equal(selected, defaultDevice);
  await f.media.startMicrophoneCapture();
  assert.equal(selected, usb);
  assert.equal(f.events.at(-1), 'start-external');
  captures[0].handlers.get('readData')(new ArrayBuffer(960));
  assert.equal(f.audioFrames[0].data.length, 960);

  await assert.rejects(f.media.switchMicrophone(devices[1].id), { code: 'OPERATION_NOT_ALLOWED' });
  assert.equal(captures[0].state, 4);
  assert.equal(captures[1].state, 4);
  assert.equal(captures[2].state, 2);
  assert.equal(selected, usb);
  assert.equal(f.media.currentTrack, stream.videoTrack);
  captures[0].handlers.get('readData')(new ArrayBuffer(960));
  assert.equal(f.audioFrames.length, 1);

  await f.media.switchMicrophone();
  assert.equal(selected, defaultDevice);
  assert.equal(captures[2].state, 4);
  assert.equal(f.events.at(-1), 'start-microphone');
  await f.media.stopLocalStream();
});

test('enabled camera checks permission at creation, captures only on request and preserves configuration across switch/reconnect', async () => {
  const f = fixture();
  await f.create(true);
  assert.equal(f.media.hasAudio, true);
  assert.deepEqual(f.events, ['camera-permission', 'microphone-permission']);
  await f.media.startMicrophoneCapture();
  await f.media.startMicrophoneCapture();
  await f.media.switchCamera(f.media.cameraToggleTarget());
  assert.equal(f.media.hasAudio, true);
  assert.equal(f.events.filter(e => e === 'start-microphone').length, 1);
  assert.equal(f.events.includes('stop-microphone'), false);
  await f.media.stopMicrophoneCapture();
  await f.media.stopMicrophoneCapture();
  assert.equal(f.media.hasAudio, true);
  await f.media.startMicrophoneCapture();
  f.media.prepareForClose();
  assert.deepEqual(f.events.slice(2), ['start-microphone', 'stop-microphone', 'start-microphone', 'stop-microphone']);
  await f.media.stopLocalStream();
  assert.equal(f.media.hasAudio, false);
  await f.create(false);
  await f.media.startMicrophoneCapture();
  assert.equal(f.events.filter(e => e === 'start-microphone').length, 2);
  await f.media.stopLocalStream();
});

test('microphone permission denial rolls back creation before camera capture and permits retry', async () => {
  const f = fixture();
  f.controls.denied = true;
  await assert.rejects(f.create(true), { code: 'MICROPHONE_PERMISSION_DENIED' });
  assert.equal(f.media.currentTrack, null);
  assert.equal(f.media.hasAudio, false);
  assert.equal(f.cameraCalls.some(call => call[0] === 'camera-open'), false);
  assert.equal(f.events.includes('start-microphone'), false);
  f.controls.denied = false;
  await f.create(true);
  await f.media.stopLocalStream();
});

test('partial microphone startup failure is still stopped; a failed stop remains retryable', async () => {
  const f = fixture();
  await f.create(true);
  const original = new f.XmaxError(f.Code.RTC_ERROR, 'start failed');
  f.controls.startFailure = original;
  await assert.rejects(f.media.startMicrophoneCapture(), error => error === original);
  f.controls.stopFailure = new f.XmaxError(f.Code.RTC_ERROR, 'stop failed');
  await assert.rejects(f.media.stopMicrophoneCapture(), error => error === f.controls.stopFailure);
  f.controls.stopFailure = null;
  await f.media.stopMicrophoneCapture();
  f.controls.startFailure = null;
  await f.media.startMicrophoneCapture();
  await f.media.stopLocalStream();
  assert.deepEqual(f.events.slice(2), ['start-microphone', 'stop-microphone', 'stop-microphone', 'start-microphone', 'stop-microphone', 'destroy']);
});

test('RTC explicitly selects internal microphone or external PCM input and checks native failures', () => {
  const events = [];
  const load = loadEts({
    '@kit.ArkTS': { util: {} },
    '@bytertc/volcenginertc': { MirrorType: { kMirrorTypeNone: 0 },
      AudioSourceType: { kAudioSourceTypeInternal: 1, kAudioSourceTypeExternal: 0 } },
    XmaxLogger: { XmaxLogger: {} }, RtcEngineManager: {}
  });
  const { RtcManager } = load('foundation/rtc/RtcManager.ets');
  const rtc = new RtcManager({});
  const engine = {
    setAudioSourceType(type) { events.push(['source', type]); return 0; },
    startAudioCapture() { events.push(['start']); return 0; },
    stopAudioCapture() { events.push(['stop']); return 0; }
  };
  rtc.engineLease = { engine };
  rtc.startMicrophoneCapture(); rtc.stopMicrophoneCapture();
  rtc.startExternalAudioSource(); rtc.stopExternalAudioSource();
  rtc.startMicrophoneCapture();
  assert.deepEqual(events, [['source', 1], ['start'], ['stop'], ['source', 0], ['start'], ['stop'], ['source', 1], ['start']]);
  engine.startAudioCapture = () => -1;
  assert.throws(() => rtc.startMicrophoneCapture(), { code: 'RTC_ERROR' });
  engine.stopAudioCapture = () => -1;
  assert.throws(() => rtc.stopMicrophoneCapture(), { code: 'RTC_ERROR' });
  rtc.engineLease = null;
  assert.doesNotThrow(() => rtc.stopMicrophoneCapture());
});

test('failed camera switch and restoration stop the microphone when the local track is lost', async () => {
  const f = fixture();
  await f.create(true);
  await f.media.startMicrophoneCapture();
  f.media.cameraController.startCamera = async () => { throw new f.XmaxError(f.Code.MEDIA_ERROR, 'capture unavailable'); };
  await assert.rejects(f.media.switchCamera(f.media.cameraToggleTarget()), { code: 'MEDIA_ERROR' });
  assert.equal(f.media.currentTrack, null);
  assert.equal(f.media.hasAudio, false);
  assert.equal(f.events.at(-1), 'stop-microphone');
  await f.media.stopLocalStream();
});
