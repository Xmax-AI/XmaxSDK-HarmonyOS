const test = require('node:test');
const assert = require('node:assert/strict');
const { randomUUID } = require('node:crypto');
const { loadEts } = require('./ets-loader.cjs');

const settle = async () => { for (let i = 0; i < 30; i++) await Promise.resolve(); };
const outcome = pending => pending.then(() => null, error => error);

function deferred() {
  let resolve;
  const promise = new Promise(complete => { resolve = complete; });
  return { promise, resolve };
}

async function fixture(t) {
  const timers = new Map(), attempts = [], relays = [], roomMessages = [], logs = [];
  let nextTimer = 0, now = 0;
  const load = loadEts({
    '@kit.ArkTS': { util: { generateRandomUUID: () => randomUUID() } },
    '@kit.BasicServicesKit': { deviceInfo: { distributionOSVersion: '5.1.0', productModel: 'Test' } },
    '@ohos.systemDateTime': { default: { TimeType: { ACTIVE: 0 }, getUptime: () => now * 1000000 } },
    XmaxLogger: { XmaxLogger: {
      debug() {}, error() {},
      info(message) { logs.push(typeof message === 'function' ? message() : message); },
      warn(message) { logs.push(typeof message === 'function' ? message() : message); }
    } },
    RoomHeartbeat: { RoomHeartbeat: class { start() {} stop() {} } }
  }, {
    setTimeout(callback, delay) { timers.set(++nextTimer, { callback, delay }); return nextTimer; },
    clearTimeout(id) { timers.delete(id); }
  });
  const { RoomController } = load('stream/room/RoomController.ets');
  const { RealtimeEventRelayService } = load('service/realtime/RealtimeEventRelayService.ets');
  const { RealtimeVideoFormat } = load('service/realtime/RealtimeVideoFormat.ets');
  const { RealtimeContext } = load('service/realtime/RealtimeContext.ets');
  const { ImageSize } = load('service/media/ImageSize.ets');
  const f = {
    timers, attempts, relays, roomMessages, logs,
    format: new RealtimeVideoFormat(1080, 1920, 30),
    context: new RealtimeContext('prompt'),
    size: new ImageSize(704, 1280),
    sendRtc: async () => {},
    sendHttp: async ({ data }) => ({ xid: data.xid, accepted: false }),
    at(milliseconds) { now = milliseconds; },
    ack(xid, user = 'bot', count = 1, recipient = 'local') {
      room.receive(user, JSON.stringify({ event: 'xid_ack', xid, count, user_id: recipient }));
    },
    async advance(delay) {
      for (const [id, timer] of timers) {
        if (timer.delay <= delay) {
          timers.delete(id);
          timer.callback();
        }
      }
      await settle();
    }
  };
  const room = new RoomController({
    async joinRoom() {}, async leaveRoom() {},
    sendRoomMessage(message) { roomMessages.push(JSON.parse(message)); },
    async sendRoomCommand(message, cancellation) {
      const payload = JSON.parse(message);
      attempts.push(payload);
      await f.sendRtc(payload, cancellation);
    }
  }, new RealtimeEventRelayService({
    async post(path, body, cancellation) {
      assert.equal(path, '/client-event/relay');
      assert.equal(body.sessionId, 'session');
      assert.equal(body.modelId, 'model-instance');
      relays.push(body.data);
      return f.sendHttp(body, cancellation);
    }
  }));
  await room.join({ roomId: 'room', userId: 'local', token: 'test-token', botName: 'bot' }, () => {}, {
    id: 'session', modelId: 'model-instance'
  });
  t.after(async () => { await room.leave(); assert.equal(timers.size, 0); });
  return { ...f, room, transports: f };
}

test('start, conditions and return size use identical payloads and accept an HTTP duplicate receipt', async t => {
  const f = await fixture(t);
  f.transports.sendRtc = async () => { throw new Error('RTC unavailable'); };
  await f.room.startGeneration('task', f.format, f.context);
  await f.room.changeGenerationCondition('task', f.format, f.context);
  await f.room.changeTargetSize('task', f.size);
  assert.deepEqual(f.attempts, f.relays);
  assert.deepEqual(f.attempts.map(payload => payload.event), ['start', 'change_condition', 'change_target_size']);
  assert.equal(f.logs.filter(log => log.startsWith('HTTP 信令转发 (') && log.includes('accepted: false')).length, 3);
  const ids = f.attempts.map(payload => payload.xid);
  assert.equal(new Set(ids).size, 3);
  for (const id of ids) f.ack(id);
  assert.equal(f.timers.size, 0);
});

test('failed HTTP can recover via an RTC retry, and only valid service receipts stop retries', async t => {
  const f = await fixture(t);
  f.transports.sendHttp = async () => {
    f.at(12.75);
    throw new Error('HTTP unavailable');
  };
  f.transports.sendRtc = async () => {
    if (f.attempts.length < 2) throw new Error('RTC first delivery failed');
  };
  const starting = f.room.startGeneration('task', f.format, f.context);
  await settle();
  const { xid } = f.attempts[0];
  f.ack(xid, 'other-user');
  f.ack(xid, 'bot', 0);
  f.ack(xid, 'bot', 1, 'other-recipient');
  await f.advance(300);
  await starting;
  assert.equal(f.attempts.length, 2);
  assert.deepEqual(f.attempts[0], f.attempts[1]);
  assert.equal(f.relays.length, 1);
  f.ack(xid);
  const ack = f.logs.find(log => log.startsWith('房间信令已确认'));
  assert.match(ack, /类型：xid_ack\n├─ 命令：start/);
  assert.ok(ack.includes(`xid: ${xid}\n├─ count: 1\n└─ 发送次数：2`));
  const relayFailure = f.logs.find(log => log.startsWith('HTTP 信令转发失败'));
  assert.ok(relayFailure.includes(`event: start, xid: ${xid}\n├─ elapsed: 12 ms\n└─ HTTP unavailable`));
  await f.advance(6000);
  assert.equal(f.attempts.length, 2);
  assert.equal(f.timers.size, 0);
});

test('stopping and replacing a task cancel relay waits and suppress old retry callbacks', async t => {
  const f = await fixture(t), nativeResult = deferred();
  const cancelled = [];
  f.transports.sendRtc = (_payload, cancellation) => cancellation.wait(nativeResult.promise);
  f.transports.sendHttp = ({ data }, cancellation) =>
    cancellation.wait(nativeResult.promise).catch(error => { cancelled.push(data.uid); throw error; });

  const old = outcome(f.room.startGeneration('old-task', f.format, f.context));
  await settle();
  const staleTimers = [...f.timers.values()];
  f.room.stopGeneration('old-task');
  assert.equal((await old).code, 'CANCELLED');
  await settle();
  assert.equal(f.roomMessages.at(-1).event, 'stop');
  assert.deepEqual(cancelled, ['old-task']);
  assert.equal(f.timers.size, 0);

  f.transports.sendRtc = async () => {};
  f.transports.sendHttp = async ({ data }) => ({ xid: data.xid, accepted: true });
  await f.room.startGeneration('new-task', f.format, f.context);
  nativeResult.resolve();
  for (const timer of staleTimers) timer.callback();
  await settle();
  assert.deepEqual(f.attempts.map(payload => payload.uid), ['old-task', 'new-task']);
  assert.equal(f.relays.length, 2);
  f.ack(f.attempts.at(-1).xid);
});

test('an invalid HTTP receipt cannot turn total transport failure into success', async t => {
  const f = await fixture(t);
  f.transports.sendRtc = async () => { throw new Error('RTC unavailable'); };
  f.transports.sendHttp = async () => ({ xid: 'different-command', accepted: true });
  const starting = outcome(f.room.startGeneration('task', f.format, f.context));
  await settle();
  await f.advance(6000);
  assert.ok(await starting);
  assert.equal(f.timers.size, 0);
});

for (const earlyAck of [true, false]) {
  test(`${earlyAck ? 'an early ACK' : 'the retry deadline'} preserves the original RTC send and HTTP relay`, async t => {
    const f = await fixture(t), rtc = deferred(), relay = deferred();
    let initialCancellation, relayCancellation;
    f.transports.sendRtc = (_payload, cancellation) => {
      initialCancellation ??= cancellation;
      return cancellation.wait(rtc.promise);
    };
    f.transports.sendHttp = ({ data }, cancellation) => {
      relayCancellation = cancellation;
      return cancellation.wait(relay.promise).then(() => ({ xid: data.xid, accepted: true }));
    };
    const sent = f.room.startGeneration('task', f.format, f.context);
    let resolved = false;
    void sent.then(() => { resolved = true; }, () => {});
    await settle();
    if (earlyAck) {
      f.ack(f.attempts[0].xid);
      assert.equal(f.timers.size, 0);
    }
    await f.advance(6000);
    assert.equal(resolved, false);
    assert.doesNotThrow(() => initialCancellation.ensureActive());
    assert.doesNotThrow(() => relayCancellation.ensureActive());
    rtc.resolve();
    await sent;
    assert.doesNotThrow(() => relayCancellation.ensureActive());
    await f.room.leave();
    assert.throws(() => relayCancellation.ensureActive(), { code: 'CANCELLED' });
    relay.resolve();
  });
}

test('superseding a queued condition retains the earlier start submission barrier', async t => {
  const f = await fixture(t), rtc = deferred();
  f.transports.sendRtc = (payload, cancellation) =>
    payload.event === 'start' ? cancellation.wait(rtc.promise) : Promise.resolve();
  f.transports.sendHttp = async () => { throw new Error('HTTP unavailable'); };
  const start = f.room.startGeneration('task', f.format, f.context);
  const stale = outcome(f.room.changeGenerationCondition('task', f.format, { prompt: 'stale' }));
  const latest = f.room.changeGenerationCondition('task', f.format, { prompt: 'latest' });
  assert.equal((await stale).code, 'CANCELLED');
  await settle();
  assert.deepEqual(f.attempts.map(payload => payload.event), ['start']);

  rtc.resolve();
  await start;
  await latest;
  assert.deepEqual(f.attempts.map(payload => payload.event), ['start', 'change_condition']);
  assert.equal(f.attempts.at(-1).params.prompt, 'latest');
});
