import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:yamibo_forum_client/yamibo_forum_client_contracts.dart';
import 'package:yuri300/features/thread/domain/services/forum_post_image_source_collector.dart';
import 'package:yuri300/features/updates/data/services/updates_cover_cache_store.dart';
import 'package:yuri300/features/updates/data/services/updates_thread_cover_service.dart';

const String _cover1 =
    'https://bbs.yamibo.com/data/attachment/forum/202612/13/cover01.jpg';
const String _cover2 =
    'https://bbs.yamibo.com/data/attachment/forum/202612/13/cover02.jpg';

const String _twoImageMessage =
    '<div>说明文字</div>'
    '<img class="file" src="$_cover1" />'
    '<img src="$_cover2" />';

ThreadPost _post(String message) {
  return ThreadPost(
    pid: '1',
    author: 'alice',
    authorId: '1',
    message: message,
    number: 1,
    isFirst: true,
    dateline: '2026-12-1 10:00',
  );
}

ThreadDetailData _detail(String tid, {required List<ThreadPost> posts}) {
  return ThreadDetailData(
    tid: tid,
    fid: '30',
    subject: '测试帖子',
    author: 'alice',
    replies: 0,
    views: 0,
    currentPage: 1,
    perPage: 1,
    posts: posts,
  );
}

typedef _ThreadDetailRead =
    DataReadResult<ThreadDetailData, ThreadDetailReadCapabilities>;

_ThreadDetailRead _success(ThreadDetailData data) {
  return DataReadSuccess<ThreadDetailData, ThreadDetailReadCapabilities>(
    data: data,
    capabilities: ThreadDetailSourceCapabilities.full.toReadCapabilities(),
    metadata: const DataReadMetadata.network(),
  );
}

const _ThreadDetailRead _failure =
    DataReadFailure<ThreadDetailData, ThreadDetailReadCapabilities>(
      kind: DataReadFailureKind.network,
      diagnosticMessage: 'boom',
    );

class _FakeThreadRepository implements ThreadRepository {
  _FakeThreadRepository(this._handler);

  final Future<_ThreadDetailRead> Function(String tid, int page) _handler;
  final requestedTids = <String>[];
  final requestedPages = <int>[];

  @override
  ThreadDetailSourceCapabilities get capabilities =>
      ThreadDetailSourceCapabilities.full;

  @override
  Future<_ThreadDetailRead> getThreadDetail({
    required String tid,
    int page = 1,
    ThreadDetailQuery query = const ThreadDetailQuery(),
  }) {
    requestedTids.add(tid);
    requestedPages.add(page);
    return _handler(tid, page);
  }
}

class _FakeCacheStore implements UpdatesCoverCacheStore {
  _FakeCacheStore({this.content, this.readThrows = false, this.readGate});

  String? content;
  final bool readThrows;
  final Future<String?>? readGate;

  @override
  Future<String?> readString(String key) async {
    final gate = readGate;
    if (gate != null) {
      return gate;
    }
    if (readThrows) {
      throw StateError('read boom');
    }
    return content;
  }

  @override
  Future<void> writeString(String key, String value) async {
    content = value;
  }
}

UpdatesThreadCoverService _service(_FakeThreadRepository repository) {
  return UpdatesThreadCoverService(
    repository: repository,
    imageCollector: const ForumPostImageSourceCollector(),
  );
}

void main() {
  test('resolves the first content image of the first post', () async {
    final repository = _FakeThreadRepository(
      (tid, page) async =>
          _success(_detail(tid, posts: <ThreadPost>[_post(_twoImageMessage)])),
    );
    expect(await _service(repository).coverUrlFor('301'), _cover1);
    expect(repository.requestedTids, <String>['301']);
    expect(repository.requestedPages, <int>[1]);
  });

  test('memoizes the resolved cover per tid', () async {
    var reads = 0;
    final repository = _FakeThreadRepository((tid, page) {
      reads++;
      return Future<_ThreadDetailRead>.value(
        _success(_detail(tid, posts: <ThreadPost>[_post(_twoImageMessage)])),
      );
    });
    final service = _service(repository);
    expect(await service.coverUrlFor('302'), _cover1);
    expect(await service.coverUrlFor('302'), _cover1);
    expect(reads, 1);
  });

  test('concurrent misses share one in-flight request', () async {
    final gate = Completer<_ThreadDetailRead>();
    final repository = _FakeThreadRepository((tid, page) => gate.future);
    final service = _service(repository);
    final first = service.coverUrlFor('303');
    final second = service.coverUrlFor('303');
    expect(identical(first, second), isTrue);
    gate.complete(
      _success(_detail('303', posts: <ThreadPost>[_post(_twoImageMessage)])),
    );
    expect(await first, _cover1);
    expect(await second, _cover1);
    expect(repository.requestedTids, <String>['303']);
  });

  test('caches the null answer of a thread without images', () async {
    var reads = 0;
    final repository = _FakeThreadRepository((tid, page) {
      reads++;
      return Future<_ThreadDetailRead>.value(
        _success(_detail(tid, posts: <ThreadPost>[_post('<div>纯文本</div>')])),
      );
    });
    final service = _service(repository);
    expect(await service.coverUrlFor('304'), isNull);
    expect(await service.coverUrlFor('304'), isNull);
    expect(reads, 1);
  });

  test('returns null when the thread has no posts', () async {
    final repository = _FakeThreadRepository(
      (tid, page) async => _success(_detail(tid, posts: const <ThreadPost>[])),
    );
    expect(await _service(repository).coverUrlFor('305'), isNull);
  });

  test('does not cache a failed read and retries later', () async {
    var fail = true;
    final repository = _FakeThreadRepository(
      (tid, page) async => fail
          ? _failure
          : _success(
              _detail(tid, posts: <ThreadPost>[_post(_twoImageMessage)]),
            ),
    );
    final service = _service(repository);
    expect(await service.coverUrlFor('306'), isNull);
    fail = false;
    expect(await service.coverUrlFor('306'), _cover1);
    expect(repository.requestedTids, <String>['306', '306']);
  });

  test('bounds concurrent cover reads to the pacing chain count', () async {
    // Regression for the paced-concurrency change: distinct covers must
    // overlap on a few serial chains instead of one strict tail gate. Six
    // blocked reads must push concurrency above one (never strictly serial)
    // but never past the chain count (WAF-safe pacing stays intact).
    final controllers = <String, Completer<_ThreadDetailRead>>{};
    var inFlight = 0;
    var maxInFlight = 0;
    final repository = _FakeThreadRepository((tid, page) {
      inFlight++;
      if (inFlight > maxInFlight) {
        maxInFlight = inFlight;
      }
      final completer = Completer<_ThreadDetailRead>();
      controllers[tid] = completer;
      return completer.future.whenComplete(() => inFlight--);
    });
    final service = UpdatesThreadCoverService(
      repository: repository,
      imageCollector: const ForumPostImageSourceCollector(),
      cooldown: Duration.zero,
    );
    final tids = <String>['801', '802', '803', '804', '805', '806'];
    final futures = <Future<String?>>[
      for (final tid in tids) service.coverUrlFor(tid),
    ];
    await pumpEventQueue();
    expect(maxInFlight, greaterThan(1), reason: 'covers must overlap');
    expect(
      maxInFlight,
      lessThanOrEqualTo(3),
      reason: 'pacing bounds concurrency to the chain count',
    );
    // Release in waves: complete every started cover, pump so the next chain
    // slot picks up the following tid, repeat until all six resolve.
    for (var wave = 0; wave < tids.length; wave++) {
      for (final entry in controllers.entries.toList()) {
        if (!entry.value.isCompleted) {
          entry.value.complete(
            _success(
              _detail(entry.key, posts: <ThreadPost>[_post(_twoImageMessage)]),
            ),
          );
        }
      }
      await pumpEventQueue();
    }
    expect(await Future.wait(futures), everyElement(_cover1));
    expect(maxInFlight, lessThanOrEqualTo(3));
  });

  test(
    'a warmed cover is served from disk without touching the network',
    () async {
      final now = DateTime.now().millisecondsSinceEpoch;
      final cacheStore = _FakeCacheStore(
        content: '{"901":{"u":"$_cover1","t":$now}}',
      );
      var networkReads = 0;
      final repository = _FakeThreadRepository((tid, page) {
        networkReads++;
        return Future.value(
          _success(_detail(tid, posts: <ThreadPost>[_post(_twoImageMessage)])),
        );
      });
      final service = UpdatesThreadCoverService(
        repository: repository,
        imageCollector: const ForumPostImageSourceCollector(),
        cacheStore: cacheStore,
      );
      expect(await service.coverUrlFor('901'), _cover1);
      expect(networkReads, 0);
    },
  );

  test('an expired warmed entry is ignored and re-resolved', () async {
    final stale = DateTime.now()
        .subtract(const Duration(days: 8))
        .millisecondsSinceEpoch;
    final cacheStore = _FakeCacheStore(
      content: '{"902":{"u":"$_cover1","t":$stale}}',
    );
    var networkReads = 0;
    final repository = _FakeThreadRepository((tid, page) {
      networkReads++;
      return Future.value(
        _success(_detail(tid, posts: <ThreadPost>[_post(_twoImageMessage)])),
      );
    });
    final service = UpdatesThreadCoverService(
      repository: repository,
      imageCollector: const ForumPostImageSourceCollector(),
      cacheStore: cacheStore,
    );
    expect(await service.coverUrlFor('902'), _cover1);
    expect(networkReads, 1);
  });

  test('a broken cache read degrades to the network', () async {
    final cacheStore = _FakeCacheStore(readThrows: true);
    var networkReads = 0;
    final repository = _FakeThreadRepository((tid, page) {
      networkReads++;
      return Future.value(
        _success(_detail(tid, posts: <ThreadPost>[_post(_twoImageMessage)])),
      );
    });
    final service = UpdatesThreadCoverService(
      repository: repository,
      imageCollector: const ForumPostImageSourceCollector(),
      cacheStore: cacheStore,
    );
    expect(await service.coverUrlFor('903'), _cover1);
    expect(networkReads, 1);
  });

  test('resolved covers are persisted for the next cold start', () async {
    final cacheStore = _FakeCacheStore();
    final repository = _FakeThreadRepository(
      (tid, page) async =>
          _success(_detail(tid, posts: <ThreadPost>[_post(_twoImageMessage)])),
    );
    final service = UpdatesThreadCoverService(
      repository: repository,
      imageCollector: const ForumPostImageSourceCollector(),
      cacheStore: cacheStore,
      flushDelay: const Duration(milliseconds: 10),
    );
    expect(await service.coverUrlFor('904'), _cover1);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(cacheStore.content, contains('904'));
    expect(cacheStore.content, contains(_cover1));
  });

  test(
    'a hung cache read times out and falls through to the network',
    () async {
      final cacheStore = _FakeCacheStore(readGate: Completer<String?>().future);
      var networkReads = 0;
      final repository = _FakeThreadRepository((tid, page) {
        networkReads++;
        return Future.value(
          _success(_detail(tid, posts: <ThreadPost>[_post(_twoImageMessage)])),
        );
      });
      final service = UpdatesThreadCoverService(
        repository: repository,
        imageCollector: const ForumPostImageSourceCollector(),
        cacheStore: cacheStore,
        warmTimeout: const Duration(milliseconds: 50),
      );
      expect(await service.coverUrlFor('905'), _cover1);
      expect(networkReads, 1);
    },
  );
}
