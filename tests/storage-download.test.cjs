const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { fileURLToPath } = require('node:url');
const { loadEts } = require('./ets-loader.cjs');

const remoteUrl = 'https://example.invalid/result';

function fixture(t) {
  const directory = fs.mkdtempSync(path.join(os.tmpdir(), 'xmax-download-test-'));
  t.after(() => fs.rmSync(directory, { recursive: true, force: true }));

  const fileIo = {
    OpenMode: {
      READ_ONLY: fs.constants.O_RDONLY,
      WRITE_ONLY: fs.constants.O_WRONLY,
      CREATE: fs.constants.O_CREAT,
      DIR: fs.constants.O_DIRECTORY
    },
    accessSync: fs.existsSync,
    mkdirSync: (filePath, recursive) => fs.mkdirSync(filePath, { recursive }),
    mkdtempSync: fs.mkdtempSync,
    openSync(filePath, flags) {
      const fd = fs.openSync(filePath, flags);
      return { fd, get path() { return fs.realpathSync(filePath); } };
    },
    closeSync: file => fs.closeSync(file.fd),
    writeSync: (fd, data) => fs.writeSync(fd, Buffer.from(data)),
    renameSync: fs.renameSync,
    unlinkSync: fs.unlinkSync,
    rmdirSync: fs.rmdirSync
  };
  const requests = [];
  const http = {
    RequestMethod: { GET: 'GET' },
    createHttp() {
      const listeners = new Map();
      const request = {
        on: (name, listener) => listeners.set(name, listener),
        requestInStream(url, options, complete) {
          this.url = url;
          this.options = options;
          this.complete = complete;
        },
        headers: headers => listeners.get('headersReceive')(headers),
        data: data => listeners.get('dataReceive')(Uint8Array.from(Buffer.from(data)).buffer),
        finish(status = 200) { this.complete(undefined, status); },
        fail(error) { this.complete(error); },
        destroy() { this.destroyed = true; }
      };
      requests.push(request);
      return request;
    }
  };
  let nextTimer = 0;
  const timers = new Map();
  const load = loadEts({
    '@kit.ArkTS': { uri: { URI: class {
      constructor(value) {
        const url = new URL(value);
        this.scheme = url.protocol.slice(0, -1);
        this.host = url.host;
      }
    } } },
    '@kit.CoreFileKit': { fileIo, fileUri: { FileUri: class {
      constructor(value) { this.path = fileURLToPath(value); }
    } } },
    '@kit.MediaKit': {},
    '@kit.NetworkKit': { http },
    '@tencentcloud/cos': {},
    XmaxLogger: { XmaxLogger: {} }
  }, {
    setTimeout(callback) {
      const id = ++nextTimer;
      timers.set(id, callback);
      return id;
    },
    clearTimeout: id => timers.delete(id)
  });
  const { XmaxStorageManager } = load('core/storage/XmaxStorageManager.ets');
  return { directory, fileIo, manager: new XmaxStorageManager({}, {}), requests, timers };
}

function progressValues(progress) {
  return [progress.completedBytes, progress.totalBytes, progress.fractionCompleted];
}

test('image downloads stream partial writes and replace the destination after completion', async t => {
  const { directory, fileIo, manager, requests, timers } = fixture(t);
  const destination = path.join(directory, 'image.jpg');
  fs.writeFileSync(destination, 'previous');
  fileIo.writeSync = (fd, data) => fs.writeSync(fd, Buffer.from(data), 0, 1);
  const progress = [];
  const result = manager.downloadImage(remoteUrl, destination, value => {
    progress.push(progressValues(value));
    throw new Error('progress observer failure');
  });
  const [request] = requests;
  assert.equal(request.url, remoteUrl);
  assert.equal(request.options.method, 'GET');
  request.headers({ 'Content-Length': '6' });
  request.data('abc');
  assert.equal(fs.readFileSync(destination, 'utf8'), 'previous');
  assert.deepEqual(progress, [[3, 6, 0.5]]);
  request.data('def');
  assert.equal(fs.readFileSync(destination, 'utf8'), 'previous');
  request.finish();
  const file = await result;
  assert.deepEqual({ ...file }, { filePath: destination, byteCount: 6 });
  assert.equal(fs.readFileSync(destination, 'utf8'), 'abcdef');
  assert.deepEqual(progress, [[3, 6, 0.5], [6, 6, 1], [6, 6, 1]]);
  assert.deepEqual(fs.readdirSync(directory), ['image.jpg']);
  assert.equal(request.destroyed, true);
  assert.equal(timers.size, 0);
});

test('video downloads accept a File, preserving the caller handle and reporting unknown length', async t => {
  const { directory, fileIo, manager, requests } = fixture(t);
  const destination = path.join(directory, 'video.mp4');
  fs.writeFileSync(destination, 'previous');
  const handle = fileIo.openSync(destination, fileIo.OpenMode.READ_ONLY);
  t.after(() => fileIo.closeSync(handle));

  const progress = [];
  const result = manager.downloadVideo(new URL(remoteUrl), handle, value => progress.push(progressValues(value)));
  const [request] = requests;
  assert.equal(request.url, remoteUrl);
  request.headers({ 'Transfer-Encoding': 'chunked' });
  request.data('new video');
  request.finish();
  const file = await result;
  assert.equal(file.filePath, fs.realpathSync(destination));
  assert.equal(file.byteCount, 9);
  assert.equal(fs.readFileSync(file.filePath, 'utf8'), 'new video');
  assert.equal(fs.readFileSync(handle.fd, 'utf8'), 'previous');
  assert.deepEqual(progress, [[9, -1, 0], [9, 9, 1]]);
});

test('a redirect length carried by the platform does not truncate the final download', async t => {
  const { directory, manager, requests } = fixture(t);
  const destination = path.join(directory, 'video.mp4');
  const result = manager.downloadVideo(remoteUrl, destination);
  const [request] = requests;
  const redirectHeaders = { location: 'https://example.invalid/video', 'content-length': '0' };
  request.headers(redirectHeaders);
  request.headers({ ...redirectHeaders, 'content-type': 'video/mp4' });
  request.data('video');
  request.finish();
  assert.equal((await result).byteCount, 5);
  assert.equal(fs.readFileSync(destination, 'utf8'), 'video');
});

test('downloads create parents and reject concurrent writes to the same resolved destination', async t => {
  const { directory, manager, requests } = fixture(t);
  const parent = path.join(directory, 'one', 'two');
  const destination = path.join(parent, 'video.mp4');
  const first = manager.downloadVideo(remoteUrl, destination);
  assert.ok(fs.statSync(parent).isDirectory());
  const alias = path.join(directory, 'alias');
  fs.symlinkSync(parent, alias);
  await assert.rejects(manager.downloadImage(remoteUrl, path.join(alias, 'video.mp4')), {
    code: 'INVALID_CONFIGURATION'
  });

  const otherDestination = path.join(parent, 'other.jpg');
  const distinct = manager.downloadImage(remoteUrl, otherDestination);
  assert.equal(requests.length, 2);
  requests[1].finish(204);
  assert.equal((await distinct).byteCount, 0);
  requests[0].data('video');
  requests[0].finish();
  await first;
  assert.equal(fs.readFileSync(destination, 'utf8'), 'video');

  const retry = manager.downloadVideo(remoteUrl, destination);
  requests[2].finish(204);
  assert.equal((await retry).byteCount, 0);
  assert.deepEqual(fs.readdirSync(parent).sort(), ['other.jpg', 'video.mp4']);
});

for (const failure of ['HTTP status', 'short body', 'interrupted connection', 'write', 'rename', 'idle timeout']) {
  test(`a failed download preserves the destination and removes staging after ${failure}`, async t => {
    const { directory, fileIo, manager, requests, timers } = fixture(t);
    const destination = path.join(directory, 'video.mp4');
    fs.writeFileSync(destination, 'previous');
    if (failure === 'write') fileIo.writeSync = () => 0;
    if (failure === 'rename') fileIo.renameSync = () => { throw new Error('rename failed'); };
    const result = manager.downloadVideo(remoteUrl, destination);
    const [request] = requests;
    request.headers({ 'Content-Length': failure === 'short body' ? '6' : '3' });
    request.data('abc');
    if (failure === 'HTTP status') {
      request.finish(404);
    } else if (failure === 'interrupted connection') {
      request.fail(new Error('connection interrupted'));
    } else if (failure === 'idle timeout') {
      assert.equal(timers.size, 1);
      [...timers.values()][0]();
      request.data('late bytes');
      request.finish();
    } else {
      request.finish();
    }

    const expected = failure === 'HTTP status' ?
      { code: 'DOWNLOAD_ERROR', httpStatus: 404 } : { code: 'DOWNLOAD_ERROR' };
    await assert.rejects(result, expected);
    assert.equal(fs.readFileSync(destination, 'utf8'), 'previous');
    assert.deepEqual(fs.readdirSync(directory), ['video.mp4']);
    assert.equal(request.destroyed, true);
    assert.equal(timers.size, 0);
  });
}

test('downloads reject an invalid URL or destination before opening the request', async t => {
  const { directory, manager, requests } = fixture(t);
  const invalid = { code: 'INVALID_CONFIGURATION' };
  await assert.rejects(manager.downloadImage('file:///image.jpg', path.join(directory, 'image.jpg')), invalid);
  await assert.rejects(manager.downloadVideo(remoteUrl, ''), invalid);
  await assert.rejects(manager.downloadVideo(remoteUrl, `${directory}/`), invalid);
  assert.equal(requests.length, 0);
  assert.deepEqual(fs.readdirSync(directory), []);
});
