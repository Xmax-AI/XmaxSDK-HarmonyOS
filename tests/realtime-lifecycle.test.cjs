const test = require('node:test');
const assert = require('node:assert/strict');
const { loadEts } = require('./ets-loader.cjs');

const settle = async () => { for (let i = 0; i < 40; i++) await Promise.resolve(); };
const outcome = promise => promise.then(value => ({ value }), error => ({ error }));
function gate() {
  let resolve, reject;
  const promise = new Promise((yes, no) => { resolve = yes; reject = no; });
  return { promise, resolve, reject };
}
function fixture(cleanup) {
  const events = [], states = [], errors = [], logs = [];
  const load = loadEts({
    '@ohos.systemDateTime': { default: { TimeType: { ACTIVE: 0 }, getUptime: () => 0 } },
    XmaxLogger: { XmaxLogger: { error: (...args) => logs.push(args) } }
  });
  const { XmaxError, XmaxErrorCode: Code } = load('foundation/errors/XmaxError.ets');
  const { RealtimeState, RealtimeConnectionState: State, RealtimeReason: Reason } = load('service/realtime/RealtimeState.ets');
  const { XmaxRealtimeErrorManager } = load('core/realtime/XmaxRealtimeErrorManager.ets');
  const { XmaxRealtimeLifecycleManager, RealtimeOperationKind: Kind, RealtimeTerminationScope: Scope } =
    load('core/realtime/XmaxRealtimeLifecycleManager.ets');
  const handler = new XmaxRealtimeErrorManager();
  const lifecycleManager = new XmaxRealtimeLifecycleManager(handler, async (scope, task) => {
    events.push(`cleanup:${scope}:${task}`);
    return cleanup?.(scope, task);
  }, () => true);
  lifecycleManager.setStateListener(state => { states.push(state); events.push(`state:${state.connectionState}`); if (state.reason?.error) { events.push('error'); errors.push(state.reason.error); } });
  return { lifecycleManager, handler, Kind, Scope, State, Reason, RealtimeState, XmaxError, Code,
    events, states, errors, logs };
}

test('orientation disconnection reason survives a synchronous close escalation and clears on reconnect', async () => {
  const f = fixture();
  await f.lifecycleManager.run(f.Kind.CONNECTION, f.Scope.CONNECTION, async token => {
    f.lifecycleManager.commit(new f.RealtimeState(f.State.CONNECTED, 'session'), token);
  });
  const states = [];
  f.lifecycleManager.setStateListener(state => {
    states.push(state);
    if (state.connectionState === f.State.DISCONNECTING) {
      void f.lifecycleManager.terminate(f.Scope.ALL);
    }
  });
  await f.lifecycleManager.terminate(f.Scope.CONNECTION, f.Reason.ORIENTATION_CHANGED);
  assert.ok(f.events.includes(`cleanup:${f.Scope.ALL}:`));
  assert.deepEqual(states.slice(-2).map(state => [state.connectionState, state.reason]), [
    [f.State.DISCONNECTING, undefined],
    [f.State.IDLE, f.Reason.ORIENTATION_CHANGED]
  ]);
  await f.lifecycleManager.run(f.Kind.CONNECTION, f.Scope.CONNECTION, async token => {
    f.lifecycleManager.commit(new f.RealtimeState(f.State.CONNECTED, 'next'), token);
  });
  assert.equal(f.lifecycleManager.currentState.reason, undefined);
});

test('normal cleanup reports NORMAL and failed cleanup carries the original error', async () => {
  for (const scope of ['CONNECTION', 'ALL']) {
    const f = fixture();
    await f.lifecycleManager.run(f.Kind.CONNECTION, f.Scope.CONNECTION, async token => {
      f.lifecycleManager.commit(new f.RealtimeState(f.State.GENERATING, 'session', 'task'), token);
    });
    await f.lifecycleManager.terminate(f.Scope[scope]);
    assert.deepEqual(f.states.slice(-2).map(state => [state.connectionState, state.reason]), [
      [f.State.DISCONNECTING, undefined],
      [scope === 'ALL' ? f.State.IDLE : f.State.READY, f.Reason.NORMAL]
    ]);
    await f.lifecycleManager.run(f.Kind.CONNECTION, f.Scope.CONNECTION, async token => {
      f.lifecycleManager.commit(new f.RealtimeState(f.State.CONNECTED, 'next'), token);
    });
    assert.equal(f.lifecycleManager.currentState.reason, undefined);
    await f.lifecycleManager.terminateWithError(new f.XmaxError(f.Code.TIMEOUT, 'connection failed'), f.Scope.CONNECTION);
    assert.equal(f.lifecycleManager.currentState.connectionState, f.State.READY);
    assert.equal(f.lifecycleManager.currentState.reason.error.message, 'connection failed');
    assert.equal(f.states.at(-2).reason, undefined);
  }
});

test('one operation owns the lifecycle and overlapping calls are rejected before executing', async () => {
  const f = fixture(), blocked = gate();
  const first = f.lifecycleManager.run(f.Kind.MEDIA, f.Scope.ALL, async () => blocked.promise);
  let executed = false;
  await assert.rejects(f.lifecycleManager.run(f.Kind.CONNECTION, f.Scope.CONNECTION, async () => {
    executed = true;
  }), { code: f.Code.INVALID_CONFIGURATION });
  assert.equal(executed, false);
  blocked.resolve(42);
  assert.equal(await first, 42);
  assert.deepEqual(f.errors, []);
  assert.equal(await f.lifecycleManager.run(f.Kind.MEDIA, f.Scope.ALL, async () => 7), 7);
});

test('close invalidates stale commits and awaits non-cancellable resource creation before cleanup', async () => {
  const f = fixture(), creation = gate();
  let token;
  const running = outcome(f.lifecycleManager.run(f.Kind.CONNECTION, f.Scope.CONNECTION, async current => {
    token = current;
    f.lifecycleManager.commit(new f.RealtimeState(f.State.CONNECTING), current);
    await creation.promise;
    f.lifecycleManager.commit(new f.RealtimeState(f.State.CONNECTED, 'old-session'), current);
  }));
  const closing = f.lifecycleManager.terminate(f.Scope.ALL);
  assert.equal(f.lifecycleManager.terminate(f.Scope.CONNECTION), closing);
  await settle();
  assert.equal(f.events.some(event => event.startsWith('cleanup:')), false);
  creation.resolve();
  await closing;
  assert.equal((await running).error.code, f.Code.CANCELLED);
  assert.equal(f.lifecycleManager.currentState.connectionState, f.State.IDLE);
  assert.equal(f.states.some(state => state.connectionState === f.State.CONNECTED), false);
  assert.throws(() => f.lifecycleManager.commit(new f.RealtimeState(f.State.GENERATING), token),
    { code: f.Code.CANCELLED });
  await f.lifecycleManager.run(f.Kind.MEDIA, f.Scope.ALL, async () => {});
});

test('generation failure closes the connection and reports the original error in READY', async () => {
  const f = fixture();
  const original = new f.XmaxError(f.Code.TIMEOUT, 'first frame', 1004, 504);
  await assert.rejects(f.lifecycleManager.run(f.Kind.GENERATION, f.Scope.CONNECTION, async token => {
    f.lifecycleManager.commit(new f.RealtimeState(f.State.CONNECTED, 'session'), token);
    token.setFailureScope(f.Scope.CONNECTION);
    throw original;
  }), error => error === original);
  assert.deepEqual(f.events.slice(-3), [`cleanup:${f.Scope.CONNECTION}:`, `state:${f.State.READY}`, 'error']);
  assert.deepEqual(f.errors, [original]);
  assert.equal(f.lifecycleManager.currentState.sessionId, 'session');
});

test('preflight errors without a cleanup scope leave resources and public state intact', async () => {
  const f = fixture();
  const original = new f.XmaxError(f.Code.INVALID_CONFIGURATION, 'bad input');
  await assert.rejects(f.lifecycleManager.run(f.Kind.MEDIA, null, async () => { throw original; }),
    error => error === original);
  assert.deepEqual(f.events, [`state:${f.State.IDLE}`]);
  assert.deepEqual(f.errors, []);
});

test('background runtime error interrupts a readiness wait and survives cancellation unchanged', async () => {
  const f = fixture(), readiness = gate();
  const running = outcome(f.lifecycleManager.run(f.Kind.GENERATION, f.Scope.CONNECTION,
    token => token.wait(readiness.promise)));
  const original = new f.XmaxError(f.Code.SESSION_ERROR, 'heartbeat lost', 123, 503);
  await f.lifecycleManager.terminateWithError(original, f.Scope.CONNECTION);
  assert.equal((await running).error, original);
  assert.deepEqual(f.errors, [original]);
  assert.ok(f.events.indexOf(`cleanup:${f.Scope.CONNECTION}:`) < f.events.indexOf('error'));
  readiness.reject(new Error('late failure')); // Must be observed after cancellation.
  await settle();
});

test('concurrent disconnect/close share one task and upgrade cleanup while it is suspended', async () => {
  const cleanup = gate();
  const f = fixture(async scope => { if (scope === f.Scope.CONNECTION) await cleanup.promise; return 'session'; });
  const stopping = f.lifecycleManager.terminate(f.Scope.CONNECTION);
  await settle();
  assert.equal(f.lifecycleManager.terminate(f.Scope.CONNECTION), stopping);
  assert.equal(f.lifecycleManager.terminate(f.Scope.ALL), stopping);
  await assert.rejects(f.lifecycleManager.run(f.Kind.MEDIA, f.Scope.ALL, async () => {}),
    { code: f.Code.INVALID_CONFIGURATION });
  cleanup.resolve();
  await stopping;
  assert.deepEqual(f.events.filter(event => event.startsWith('cleanup:')),
    [`cleanup:${f.Scope.CONNECTION}:`, `cleanup:${f.Scope.ALL}:`]);
  assert.equal(f.lifecycleManager.currentState.connectionState, f.State.IDLE);
  assert.equal(f.lifecycleManager.currentState.sessionId, 'session');
  await f.lifecycleManager.run(f.Kind.MEDIA, f.Scope.ALL, async () => {});
});

test('a synchronous final-state listener can escalate to close without losing the extra cleanup', async () => {
  const f = fixture();
  await f.lifecycleManager.run(f.Kind.GENERATION, f.Scope.CONNECTION, async token => {
    f.lifecycleManager.commit(new f.RealtimeState(f.State.GENERATING, 'session', 'task'), token);
  });
  let closing;
  f.lifecycleManager.setStateListener(state => {
    if (state.connectionState === f.State.READY) {
      closing = f.lifecycleManager.terminate(f.Scope.ALL);
    }
  });
  const stopping = f.lifecycleManager.terminate(f.Scope.CONNECTION);
  await stopping;
  assert.notEqual(closing, stopping);
  await closing;
  assert.deepEqual(f.events.filter(event => event.startsWith('cleanup:')),
    [`cleanup:${f.Scope.CONNECTION}:`, `cleanup:${f.Scope.ALL}:`]);
  assert.equal(f.lifecycleManager.currentState.connectionState, f.State.IDLE);
});

test('failure state callback can close resources after internal cleanup has completed', async () => {
  const f = fixture();
  const original = new f.XmaxError(f.Code.RTC_ERROR, 'lost');
  let closing;
  f.lifecycleManager.setStateListener(state => {
    if (state.reason?.error && !closing) {
      f.errors.push(state.reason.error);
      closing = f.lifecycleManager.terminate(f.Scope.ALL);
    }
  });
  await f.lifecycleManager.terminateWithError(original, f.Scope.CONNECTION);
  await closing;
  assert.deepEqual(f.errors, [original]);
  assert.equal(f.lifecycleManager.currentState.connectionState, f.State.IDLE);
  assert.deepEqual(f.events.filter(event => event.startsWith('cleanup:')),
    [`cleanup:${f.Scope.CONNECTION}:`, `cleanup:${f.Scope.ALL}:`]);
});

test('completed tokens cannot commit and equal states do not notify twice', async () => {
  const f = fixture();
  let retained;
  await f.lifecycleManager.run(f.Kind.CONNECTION, f.Scope.CONNECTION, async token => {
    retained = token;
    const state = new f.RealtimeState(f.State.CONNECTED, 'session');
    f.lifecycleManager.commit(state, token);
    f.lifecycleManager.commit(new f.RealtimeState(f.State.CONNECTED, 'session'), token);
  });
  assert.equal(f.states.length, 2);
  assert.throws(() => f.lifecycleManager.commit(new f.RealtimeState(f.State.READY), retained),
    { code: f.Code.CANCELLED });
});

test('media preparation cancellation resets to IDLE without reason or duplicate cleanup', async () => {
  const f = fixture();
  await assert.rejects(f.lifecycleManager.run(f.Kind.MEDIA, null, async token => {
    f.lifecycleManager.commit(new f.RealtimeState(f.State.PREPARING), token);
    throw new f.XmaxError(f.Code.CANCELLED, 'creation cancelled');
  }), { code: f.Code.CANCELLED });
  assert.deepEqual(f.states.map(state => state.connectionState), [f.State.IDLE, f.State.PREPARING, f.State.IDLE]);
  assert.ok(f.states.every(state => state.reason === undefined));
  assert.equal(f.events.some(event => event.startsWith('cleanup:')), false);
  assert.deepEqual(f.logs, []);
});

test('adaptive configuration skips busy and disconnected states without changing user state or reporting errors', async () => {
  const f = fixture();
  let applied = 0;
  assert.equal(await f.lifecycleManager.runAdaptiveConfiguration(async () => { applied++; }), false);
  await f.lifecycleManager.run(f.Kind.GENERATION, null, async token => {
    f.lifecycleManager.commit(new f.RealtimeState(f.State.GENERATING, 'session', 'task', f.Reason.ORIENTATION_CHANGED), token);
    assert.equal(await f.lifecycleManager.runAdaptiveConfiguration(async () => { applied++; }), false);
  });
  const state = f.lifecycleManager.currentState, stateCount = f.states.length;
  assert.equal(await f.lifecycleManager.runAdaptiveConfiguration(async token => { token.ensureCurrent(); applied++; }), true);
  assert.equal(applied, 1);
  assert.equal(f.lifecycleManager.currentState, state);
  assert.equal(f.states.length, stateCount);
  assert.deepEqual(f.errors, []);
  await assert.rejects(f.lifecycleManager.runAdaptiveConfiguration(async () => { throw new Error('encoder'); }), /encoder/);
  assert.equal(f.lifecycleManager.hasActiveOperation(), false);
  assert.equal(await f.lifecycleManager.run(f.Kind.GENERATION, null, async () => 7), 7);
});
