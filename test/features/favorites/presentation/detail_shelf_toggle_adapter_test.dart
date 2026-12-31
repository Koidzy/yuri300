import 'package:flutter_test/flutter_test.dart';
import 'package:yamibo_forum_client/yamibo_forum_client_contracts.dart';
import 'package:yuri300/features/comic/domain/repositories/comic_repository.dart';
import 'package:yuri300/features/comic/presentation/adapters/comic_detail_adapter.dart';
import 'package:yuri300/features/favorites/domain/use_cases/unfavorite_use_cases.dart';
import 'package:yuri300/features/library_shared/domain/models/library_models.dart';
import 'package:yuri300/features/library_shared/domain/models/library_operation_failure.dart';
import 'package:yuri300/features/library_shared/domain/models/library_state_models.dart';
import 'package:yuri300/features/library_shared/domain/repositories/library_state_repository.dart';
import 'package:yuri300/features/novel/data/models/novel_models.dart';
import 'package:yuri300/features/novel/data/repositories/novel_repository.dart';
import 'package:yuri300/features/novel/presentation/adapters/novel_detail_adapter.dart';
import 'package:yuri300/features/thread/domain/models/thread_favorite_models.dart';
import 'package:yuri300/features/thread/domain/services/thread_favorite_action_service.dart';
import 'package:yuri300/features/thread/domain/thread_content_classifier.dart';

// 详情页爱心（收藏开关）契约测试：
// 漫画/小说详情适配器实现 DetailShelfToggleAdapter，把爱心点击接到
// favorites 域的取消收藏用例与 thread 域的收藏动作服务。
// 这里锁定两件事：①取消收藏必须真正调用 UnfavoriteWorkUseCase 并映射
// purged/成功/失败计数（修复前按钮从未接任何用例）；②收藏必须走
// ThreadFavoriteActionService 且只有 applied 才静默成功（AGENTS.md 写命令规则）。
// 另覆盖小说 loadHeader 在架状态不再硬编码 true 的回归。

final class _RecordingUnfavoriteWorkUseCase implements UnfavoriteWorkUseCase {
  _RecordingUnfavoriteWorkUseCase(this.result);

  UnfavoriteResult result;
  final List<UnfavoriteWorkCall> calls = <UnfavoriteWorkCall>[];

  @override
  Future<UnfavoriteResult> call({
    required String workId,
    required ThreadContentKind kind,
  }) async {
    calls.add(UnfavoriteWorkCall(workId: workId, kind: kind));
    return result;
  }

  @override
  Future<UnfavoriteResult> callMany({
    required Map<String, ThreadContentKind> workKinds,
  }) async => throw UnimplementedError();
}

final class UnfavoriteWorkCall {
  const UnfavoriteWorkCall({required this.workId, required this.kind});

  final String workId;
  final ThreadContentKind kind;
}

final class _RecordingThreadFavoriteActionService
    implements ThreadFavoriteActionService {
  _RecordingThreadFavoriteActionService(this.result);

  DataCommandResult<ThreadFavoriteActionResult> result;
  final List<FavoriteThreadCall> requests = <FavoriteThreadCall>[];

  @override
  Future<DataCommandResult<ThreadFavoriteActionResult>> favoriteThread({
    required String tid,
    String? title,
  }) async {
    requests.add(FavoriteThreadCall(tid: tid, title: title));
    return result;
  }
}

final class FavoriteThreadCall {
  const FavoriteThreadCall({required this.tid, this.title});

  final String tid;
  final String? title;
}

final class _FakeLibraryStateRepository extends Fake
    implements LibraryStateRepository {
  @override
  Future<LibraryWorkState?> getWorkState({
    required LibraryModuleKey moduleKey,
    required String workId,
  }) async => null;
}

final class _FakeComicRepository extends Fake implements ComicRepository {}

final class _FakeNovelRepository extends Fake implements NovelRepository {
  _FakeNovelRepository({this.shelfItems = const <NovelItem>[]});

  final List<NovelItem> shelfItems;

  @override
  Future<NovelItem?> getDetail({required String novelId}) async => NovelItem(
    novelId: novelId,
    sourceTid: '100',
    sourceFid: '75',
    title: 'Novel',
    author: 'Author',
    updatedAt: DateTime(2026, 1, 1),
    episodeCount: 2,
  );

  @override
  Future<List<NovelShelfCategory>> getCategories() async =>
      <NovelShelfCategory>[
        NovelShelfCategory(
          categoryId: 'default',
          name: '默认',
          sortOrder: 0,
          createdAt: DateTime(2026, 1, 1),
        ),
      ];

  @override
  Future<List<NovelItem>> getShelfItems({
    String categoryId = 'default',
  }) async => shelfItems;
}

NovelItem _novelItem(String novelId) => NovelItem(
  novelId: novelId,
  sourceTid: '100',
  sourceFid: '75',
  title: 'Novel',
  author: 'Author',
  updatedAt: DateTime(2026, 1, 1),
  episodeCount: 2,
);

DataCommandResult<ThreadFavoriteActionResult> _appliedFavorite() =>
    const DataCommandApplied<ThreadFavoriteActionResult>(
      ThreadFavoriteActionResult(parseQueued: true, alreadyFavorited: false),
    );

DataCommandResult<ThreadFavoriteActionResult> _failedFavorite() =>
    const DataCommandRejected<ThreadFavoriteActionResult>(
      DataCommandFailure(
        kind: DataCommandFailureKind.network,
        retryPolicy: DataCommandRetryPolicy.explicitOnly,
        code: 'fixture_favorite_failure',
        diagnosticMessage: 'fixture_remote_down',
      ),
    );

void main() {
  group('ComicDetailAdapter 收藏开关', () {
    test('unfavoriteWork 以 comic kind 调用取消收藏用例并映射计数', () async {
      final useCase = _RecordingUnfavoriteWorkUseCase(
        const UnfavoriteResult(
          requestedTids: <String>['11'],
          succeededTids: <String>['11'],
          failedTids: <String>[],
          purgedWorkIds: <String>[],
        ),
      );
      final adapter = ComicDetailAdapter(
        _FakeComicRepository(),
        stateRepository: _FakeLibraryStateRepository(),
        unfavoriteWorkUseCaseFactory: () => useCase,
      );

      final outcome = await adapter.unfavoriteWork(workId: 'comic:1');

      expect(useCase.calls, hasLength(1));
      expect(useCase.calls.single.workId, 'comic:1');
      expect(useCase.calls.single.kind, ThreadContentKind.comic);
      expect(outcome.purged, isFalse);
      expect(outcome.succeededCount, 1);
      expect(outcome.failedCount, 0);
    });

    test('unfavoriteWork 报告清除与部分失败', () async {
      final useCase = _RecordingUnfavoriteWorkUseCase(
        const UnfavoriteResult(
          requestedTids: <String>['11', '12'],
          succeededTids: <String>['11'],
          failedTids: <String>['12'],
          purgedWorkIds: <String>['comic:1'],
        ),
      );
      final adapter = ComicDetailAdapter(
        _FakeComicRepository(),
        stateRepository: _FakeLibraryStateRepository(),
        unfavoriteWorkUseCaseFactory: () => useCase,
      );

      final outcome = await adapter.unfavoriteWork(workId: 'comic:1');

      expect(outcome.purged, isTrue);
      expect(outcome.succeededCount, 1);
      expect(outcome.failedCount, 1);
    });

    test('unfavoriteWork 未注入用例时抛 unsupported', () async {
      final adapter = ComicDetailAdapter(
        _FakeComicRepository(),
        stateRepository: _FakeLibraryStateRepository(),
      );

      await expectLater(
        adapter.unfavoriteWork(workId: 'comic:1'),
        throwsA(
          isA<LibraryOperationException>().having(
            (error) => error.code,
            'code',
            LibraryOperationFailureCode.unsupported,
          ),
        ),
      );
    });

    test('favoriteWork applied 时透传 tid/title 且不抛错', () async {
      final service = _RecordingThreadFavoriteActionService(_appliedFavorite());
      final adapter = ComicDetailAdapter(
        _FakeComicRepository(),
        stateRepository: _FakeLibraryStateRepository(),
        favoriteActionServiceFactory: () => service,
      );

      await adapter.favoriteWork(
        workId: 'comic:1',
        sourceTid: '100',
        title: '漫画标题',
      );

      expect(service.requests, hasLength(1));
      expect(service.requests.single.tid, '100');
      expect(service.requests.single.title, '漫画标题');
    });

    test('favoriteWork 非 applied 结果抛 StateError 并携带诊断信息', () async {
      final service = _RecordingThreadFavoriteActionService(_failedFavorite());
      final adapter = ComicDetailAdapter(
        _FakeComicRepository(),
        stateRepository: _FakeLibraryStateRepository(),
        favoriteActionServiceFactory: () => service,
      );

      await expectLater(
        adapter.favoriteWork(workId: 'comic:1', sourceTid: '100'),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            contains('fixture_remote_down'),
          ),
        ),
      );
    });

    test('favoriteWork 未注入服务时抛 unsupported', () async {
      final adapter = ComicDetailAdapter(
        _FakeComicRepository(),
        stateRepository: _FakeLibraryStateRepository(),
      );

      await expectLater(
        adapter.favoriteWork(workId: 'comic:1', sourceTid: '100'),
        throwsA(
          isA<LibraryOperationException>().having(
            (error) => error.code,
            'code',
            LibraryOperationFailureCode.unsupported,
          ),
        ),
      );
    });
  });

  group('NovelDetailAdapter 收藏开关', () {
    test('unfavoriteWork 以 novel kind 调用取消收藏用例', () async {
      final useCase = _RecordingUnfavoriteWorkUseCase(
        const UnfavoriteResult(
          requestedTids: <String>['21'],
          succeededTids: <String>['21'],
          failedTids: <String>[],
          purgedWorkIds: <String>[],
        ),
      );
      final adapter = NovelDetailAdapter(
        _FakeNovelRepository(),
        stateRepository: _FakeLibraryStateRepository(),
        unfavoriteWorkUseCaseFactory: () => useCase,
      );

      final outcome = await adapter.unfavoriteWork(workId: 'novel:1');

      expect(useCase.calls, hasLength(1));
      expect(useCase.calls.single.workId, 'novel:1');
      expect(useCase.calls.single.kind, ThreadContentKind.novel);
      expect(outcome.purged, isFalse);
      expect(outcome.succeededCount, 1);
      expect(outcome.failedCount, 0);
    });

    test('loadHeader 在架状态来自分类扫描（在架为 true）', () async {
      final adapter = NovelDetailAdapter(
        _FakeNovelRepository(shelfItems: <NovelItem>[_novelItem('novel:1')]),
        stateRepository: _FakeLibraryStateRepository(),
      );

      final header = await adapter.loadHeader(workId: 'novel:1');

      expect(header.inShelf, isTrue);
    });

    test('loadHeader 不在架时为 false（修复前硬编码 true）', () async {
      final adapter = NovelDetailAdapter(
        _FakeNovelRepository(),
        stateRepository: _FakeLibraryStateRepository(),
      );

      final header = await adapter.loadHeader(workId: 'novel:1');

      expect(header.inShelf, isFalse);
    });
  });
}
