const test = require('node:test');
const assert = require('node:assert/strict');
const { loadEts } = require('./ets-loader.cjs');

function fixture() {
  const logs = [], clockCalls = [], timers = new Map();
  let now = 0, logFailure = false, nextTimer = 0;
  const load = loadEts({
    '@ohos.systemDateTime': { default: { TimeType: { ACTIVE: 7 }, getUptime(type, nanos) {
      clockCalls.push([type, nanos]);
      return now * 1000000;
    } } },
    '@kit.PerformanceAnalysisKit': { hilog: { info(_domain, _tag, _format, message) {
      if (logFailure) throw new Error('logger unavailable');
      logs.push(message);
    } } }
  }, {
    setTimeout(callback, delay) { timers.set(++nextTimer, { callback, delay }); return nextTimer; },
    clearTimeout(id) { timers.delete(id); }
  });
  const { XmaxLogger: Logger, XmaxLogLanguage: Language } = load('foundation/logging/XmaxLogger.ets');
  const { XmaxLoggerOption: Option } = load('foundation/logging/XmaxLoggerOption.ets');
  const { XmaxError, XmaxErrorCode: Code } = load('foundation/errors/XmaxError.ets');
  const { RealtimeTiming, RealtimeTimingStage: Stage } = load('service/realtime/RealtimeTiming.ets');
  const { RealtimeStartup } = load('service/realtime/RealtimeStartup.ets');
  const timing = new RealtimeTiming();
  Logger.configure(Option.PERFORMANCE);
  return { logs, clockCalls, Logger, Language, Option, XmaxError, Code, Stage, RealtimeTiming, RealtimeStartup,
    startup() { return new RealtimeStartup(timing); },
    at(value) { now = value; }, failLogging() { logFailure = true; },
    fireDeadline(delay) {
      assert.equal(timers.size, 1);
      const [timer] = timers.values();
      assert.equal(timer.delay, delay);
      timer.callback();
      assert.equal(timers.size, 0);
    }
  };
}

function body(log) {
  return log.split('\n').filter(line => line.startsWith('[Xmax][Timing]'))
    .map(line => line.slice('[Xmax][Timing]'.length).trimStart()).join('\n');
}

test('startup logs the visited phases in order, sums repeated phases and stops at first-frame readiness', () => {
  const f = fixture(), stage = f.Stage, startup = f.startup();
  let now = 0;
  for (const [phase, duration] of [
    [stage.PREVIOUS_CLEANUP, 2], [stage.LOCAL_STREAM_PREPARATION, 3], [stage.SESSION_CREATION, 10],
    [stage.RTC_INITIALIZATION, 1], [stage.LOCAL_STREAM_PREPARATION, 2], [stage.ROOM_JOIN, 8],
    [stage.PUBLICATION, 4], [stage.START_SIGNAL_SUBMISSION, 3], [stage.REMOTE_STREAM_WAIT, 7], [stage.FIRST_FRAME, 60]
  ]) {
    startup.recordStage(phase);
    f.at(now += duration);
  }
  startup.confirmReady();
  f.at(now + 100);
  startup.report();
  startup.report();
  assert.equal(f.logs.length, 1);
  assert.equal(body(f.logs[0]), [
    '实时生成启动耗时',
    '├─ 总耗时：100.0 ms',
    '├─ 等待上一轮清理：2.0 ms',
    '├─ 准备本地流：5.0 ms',
    '├─ 创建会话：10.0 ms',
    '├─ 初始化 RTC：1.0 ms',
    '├─ RTC 入房：8.0 ms',
    '├─ 发布本地流：4.0 ms',
    '├─ 提交开始信令：3.0 ms',
    '├─ 等待远端流：7.0 ms',
    '└─ 等待首帧：60.0 ms'
  ].join('\n'));
  assert.ok(f.clockCalls.every(([type, nanos]) => type === 7 && nanos === true));
  assert.equal(startup.requestTimeoutMs, undefined);
});

test('performance logs require PERFORMANCE or ALL and omit stages that were not visited', () => {
  const f = fixture();
  for (const option of [f.Option.NONE, f.Option.BUSINESS, f.Option.PERFORMANCE, f.Option.ALL]) {
    f.Logger.configure(option, f.Language.ENGLISH);
    f.at(0);
    const startup = f.startup();
    startup.recordStage(f.Stage.START_SIGNAL_SUBMISSION);
    f.at(0.2); startup.recordStage(f.Stage.REMOTE_STREAM_WAIT);
    f.at(10); startup.recordStage(f.Stage.FIRST_FRAME);
    f.at(15); startup.confirmReady(); startup.report();
  }
  assert.equal(f.logs.length, 2);
  assert.equal(body(f.logs[0]), [
    'Realtime Generation Startup Timing', '├─ Total: 15.0 ms',
    '├─ Start Signal Submission: 0.2 ms', '├─ Remote Stream Wait: 9.8 ms', '└─ First Frame Wait: 5.0 ms'
  ].join('\n'));
});

test('overlapping requests retain separate timing and phase information', () => {
  const f = fixture(), previous = f.startup();
  previous.recordStage(f.Stage.SESSION_CREATION);
  f.at(5);
  const current = f.startup();
  current.recordStage(f.Stage.PREVIOUS_CLEANUP);
  f.at(10);
  current.recordStage(f.Stage.START_SIGNAL_SUBMISSION);
  previous.report(new f.XmaxError(f.Code.NETWORK_ERROR, 'old failure', 42, 503));
  f.at(14);
  current.recordStage(f.Stage.FIRST_FRAME);
  f.at(18);
  current.confirmReady();
  current.report();
  assert.equal(f.logs.length, 2);
  assert.match(body(f.logs[0]), /停留阶段：创建会话/);
  assert.match(body(f.logs[0]), /old failure.*42.*503/);
  assert.match(body(f.logs[1]), /总耗时：13.0 ms/);
  assert.match(body(f.logs[1]), /等待上一轮清理：5.0 ms/);
  assert.doesNotMatch(body(f.logs[1]), /创建会话/);
});

test('the deadline uses remaining time and freezes the pending phase before rollback', async () => {
  const f = fixture(), startup = f.startup();
  f.Logger.configure(f.Option.PERFORMANCE, f.Language.ENGLISH);
  startup.recordStage(f.Stage.SESSION_CREATION);
  f.at(100);
  startup.recordStage(f.Stage.FIRST_FRAME);
  assert.equal(startup.requestTimeoutMs, 29900);
  let timeout;
  const result = startup.wait(() => new Promise(() => {}), error => { timeout = error; });
  const rejected = assert.rejects(result, error => error === timeout && error.code === f.Code.TIMEOUT);
  f.at(30000);
  f.fireDeadline(29900);
  await rejected;
  f.at(30150);
  startup.recordStage(f.Stage.ROOM_JOIN);
  assert.throws(() => startup.confirmReady(), error => error === timeout);
  startup.report(timeout);
  assert.equal(timeout.message, 'Realtime generation startup timed out while waiting for the first frame.');
  assert.equal(body(f.logs[0]), [
    'Incomplete Realtime Generation Startup Timing', '├─ Elapsed: 30000.0 ms',
    '├─ Pending Stage: First Frame Wait', '├─ Session Creation: 100.0 ms',
    '├─ First Frame Wait: 29900.0 ms', `└─ Failure Reason: ${timeout.message}`
  ].join('\n'));
});

test('condition updates use the remaining budget and cancelled starts produce no timing summary', async () => {
  const f = fixture(), startup = f.startup();
  startup.recordStage(f.Stage.PREVIOUS_CLEANUP);
  f.at(200);
  startup.markConditionUpdate();
  assert.equal(startup.requestTimeoutMs, 29800);
  const result = startup.wait(() => new Promise(() => {}), error => startup.report(error));
  const rejected = assert.rejects(result, {
    code: f.Code.TIMEOUT, message: 'Realtime generation timed out while updating the generation conditions.'
  });
  f.at(30000);
  f.fireDeadline(29800);
  await rejected;
  f.startup().report(new f.XmaxError(f.Code.CANCELLED, 'cancelled'));
  assert.deepEqual(f.logs, []);
});

test('clock and logging failures do not terminate generation or disable its deadline', () => {
  const f = fixture();
  for (const clock of [() => { throw new Error('clock unavailable'); }, () => NaN, () => Infinity]) {
    const startup = new f.RealtimeStartup(new f.RealtimeTiming(clock));
    startup.recordStage(f.Stage.ROOM_JOIN);
    assert.ok(startup.requestTimeoutMs > 0);
    startup.confirmReady();
    startup.report();
  }
  assert.deepEqual(f.logs, []);
  const startup = f.startup();
  startup.recordStage(f.Stage.FIRST_FRAME);
  startup.confirmReady();
  f.failLogging();
  assert.doesNotThrow(() => startup.report());
});
