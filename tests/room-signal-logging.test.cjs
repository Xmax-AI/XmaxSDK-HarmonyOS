const test = require('node:test');
const assert = require('node:assert/strict');
const { loadEts } = require('./ets-loader.cjs');

test('RTC logs text signals, forwards only current-room messages and ignores stale rooms', () => {
  const logs = [];
  const load = loadEts({
    '@bytertc/volcenginertc': { MirrorType: { kMirrorTypeNone: 0 } },
    '@kit.ArkTS': {},
    RtcEngineManager: {}, RtcQualityConverter: {}, RtcStatsLogger: {}, RtcVideoConverter: {},
    XmaxLogger: { XmaxLogger: {
      debug(message, category) { logs.push({ message: message(), category }); }
    } }
  });
  const { RtcManager } = load('foundation/rtc/RtcManager.ets');
  const rtc = new RtcManager({});
  const received = [];
  rtc.setEventListener({ onRoomSignalReceived: (user, message) => received.push({ user, message }) });
  const handlers = new Map();
  const room = { on: (event, callback) => handlers.set(event, callback) };
  rtc.pendingRoom = room;
  rtc.bindRoomEvents(room);
  const payload = '{"event":"test_completed","task_id":"test-task"}';
  handlers.get('onRoomMessageReceived')('bot', payload);
  assert.deepEqual(received, []);
  rtc.room = room;
  rtc.pendingRoom = null;
  handlers.get('onUserMessageReceived')('bot', payload);
  assert.deepEqual(received, [{ user: 'bot', message: payload }]);
  assert.equal(logs.length, 2);
  const formatted = JSON.stringify(JSON.parse(payload), null, 2).replace(/\n/g, '\n   ');
  for (const log of logs) {
    assert.equal(log.category, 'Room');
    assert.equal(log.message,
      `接收房间信令 (Receive Room Signal)\n├─ 类型：test_completed\n└─ 内容：\n   ${formatted}`);
  }
  handlers.get('onRoomMessageReceived')('bot', 'plain signal');
  assert.equal(received.length, 2);
  assert.equal(logs[2].message, '接收房间信令 (Receive Room Signal)\n└─ 内容：plain signal');
  assert.equal(rtc.room, room);
  rtc.room = null;
  handlers.get('onRoomMessageReceived')('bot', payload);
  handlers.get('onUserMessageReceived')('bot', payload);
  assert.equal(logs.length, 3);
  assert.equal(received.length, 2);
});

test('VeRTC transport waits for its native message ID and cancels owned waits on leave', async () => {
  const load = loadEts({
    '@bytertc/volcenginertc': { MirrorType: { kMirrorTypeNone: 0 } },
    '@kit.ArkTS': {},
    RtcEngineManager: {}, RtcQualityConverter: {}, RtcStatsLogger: {}, RtcVideoConverter: {},
    XmaxLogger: { XmaxLogger: {} }
  });
  const { RtcManager } = load('foundation/rtc/RtcManager.ets');
  const { RequestCancellation } = load('foundation/runtime/RequestCancellation.ets');
  const rtc = new RtcManager({});
  const handlers = new Map(), sent = [];
  const room = {
    on(event, callback) { handlers.set(event, callback); },
    sendRoomMessage(message) { return sent.push(message); },
    publishStreamVideo() {}, publishStreamAudio() {}, leaveRoom() {}, async destroy() {}
  };
  rtc.room = room;
  rtc.bindRoomEvents(room);
  const result = handlers.get('onRoomMessageSendResult');
  const first = rtc.sendRoomCommand('first', new RequestCancellation());
  const second = rtc.sendRoomCommand('second', new RequestCancellation());
  const failed = assert.rejects(first, { code: 'RTC_ERROR', message: /-10/ });
  result(2, 0);
  await second;
  result(1, -10);
  await failed;

  const pending = assert.rejects(rtc.sendRoomCommand('pending', new RequestCancellation()), { code: 'CANCELLED' });
  await rtc.leaveRoom();
  result(3, 0);
  await pending;
  assert.deepEqual(sent, ['first', 'second', 'pending']);
  assert.equal(rtc.roomMessageResults.size, 0);
});
