import 'dart:async';
import 'dart:convert';

import 'package:yuri300/features/thread/domain/services/forum_post_image_source_collector.dart';
import 'package:yuri300/features/updates/data/services/updates_cover_cache_store.dart';
import 'package:yamibo_forum_client/yamibo_forum_client_contracts.dart';

/// Resolves the cover image of one update thread: the first content image of
/// its first post, the same source 300X used for catalog covers.
///
/// Reads are memoized per tid and concurrent misses share one in-flight
/// request. A thread whose first page resolves without an image caches the
/// null answer; a failed read is *not* cached so a later scroll can retry it.
///
/// Requests are paced through a small set of independent serial chains, each
/// keeping a one-at-a-time shape plus a post-completion cooldown: a feed
/// scroll previously fired one heavy viewthread request per visible row with
/// no pacing at all, which is the exact burst pattern that trips the site's
/// WAF and then slows every other request on the shared session. The chains
/// multiply throughput for long feeds without ever forming a true burst.
/// Covers are decorative, so pacing them costs nothing visible.
///
/// Resolved URLs are also persisted through an optional [cacheStore] so a
/// cold start shows cached covers instead of re-resolving every visible row
/// over the network. The warm read is bounded by [warmTimeout] and any failure
/// degrades to the network path, so a broken cache can never block the feed.
class UpdatesThreadCoverService {
  UpdatesThreadCoverService({
    required ThreadRepository repository,
    required ForumPostImageSourceCollector imageCollector,
    this.cacheStore,
    this.cooldown = const Duration(milliseconds: 300),
    this.warmTimeout = const Duration(seconds: 2),
    this.flushDelay = const Duration(milliseconds: 800),
    this.cacheTtl = const Duration(days: 7),
    this.cacheMaxEntries = 5000,
    Future<void> Function(Duration duration)? delay,
  }) : _repository = repository,
       _imageCollector = imageCollector,
       _delay = delay ?? Future<void>.delayed;

  final ThreadRepository _repository;
  final ForumPostImageSourceCollector _imageCollector;
  final UpdatesCoverCacheStore? cacheStore;
  final Duration cooldown;
  final Duration warmTimeout;
  final Duration flushDelay;
  final Duration cacheTtl;
  final int cacheMaxEntries;
  final Future<void> Function(Duration duration) _delay;

  final Map<String, String?> _resolved = <String, String?>{};
  final Map<String, Future<String?>> _inFlight = <String, Future<String?>>{};
  // Paced concurrency: a few independent serial chains; distinct covers are
  // dealt round-robin over them. Each chain keeps the one-at-a-time shape plus
  // post-completion cooldown the original single tail gate had, so the WAF-safe
  // pacing is preserved while long feeds resolve ~_chainCount times faster.
  static const int _chainCount = 3;
  late final List<Future<void>> _tails = List<Future<void>>.filled(
    _chainCount,
    Future<void>.value(),
  );
  late final List<DateTime?> _chainCompletedAt = List<DateTime?>.filled(
    _chainCount,
    null,
  );
  int _nextChain = 0;
  // Persistent-cache state: one bounded warm read on first use; resolved URLs
  // are batched into [_dirty] and flushed on a debounce so a feed burst writes
  // the blob once instead of once per cover.
  final Map<String, _CoverCacheEntry> _dirty = <String, _CoverCacheEntry>{};
  bool _warmScheduled = false;
  Future<void>? _warmFuture;
  Timer? _flushTimer;
  bool _flushing = false;

  /// Returns the first-post cover URL of [tid], or null when the thread has
  /// no cover image (or its first page could not be read).
  Future<String?> coverUrlFor(String tid) {
    if (_resolved.containsKey(tid)) {
      return Future<String?>.value(_resolved[tid]);
    }
    final inFlight = _inFlight[tid];
    if (inFlight != null) {
      return inFlight;
    }
    final future = _load(tid);
    _inFlight[tid] = future;
    return future;
  }

  Future<String?> _load(String tid) async {
    await _ensureWarm();
    if (_resolved.containsKey(tid)) {
      // The warm read resolved this tid from disk; skip the network entirely.
      return _resolved[tid];
    }
    return _pace(() async {
      try {
        final result = await _repository.getThreadDetail(tid: tid, page: 1);
        return switch (result) {
          DataReadSuccess<ThreadDetailData, ThreadDetailReadCapabilities>(
            :final data,
          ) =>
            _remember(tid, _firstPostImageUrl(data)),
          DataReadFailure<ThreadDetailData, ThreadDetailReadCapabilities>() =>
            // Decorative only: show the placeholder and allow a retry later.
            null,
        };
      } finally {
        _inFlight.remove(tid);
      }
    });
  }

  /// Deal the request onto the next chain round-robin; each chain stays serial
  /// with a post-completion cooldown, mirroring the pacing shape of the
  /// favorite sync governor (one request at a time, wait [cooldown] after each
  /// completion) without sharing its slot budget.
  Future<T> _pace<T>(Future<T> Function() action) {
    final chain = _nextChain;
    _nextChain = (_nextChain + 1) % _chainCount;
    final previous = _tails[chain];
    late final Future<T> scheduled;
    scheduled = previous.then((_) async {
      final wait = _remainingCooldown(chain);
      if (wait > Duration.zero) {
        await _delay(wait);
      }
      try {
        return await action();
      } finally {
        _chainCompletedAt[chain] = DateTime.now();
      }
    });
    // Swallow errors so one failed cover never breaks a chain; the returned
    // value is irrelevant, only completion matters.
    _tails[chain] = scheduled.then<void>((_) {}, onError: (_) {});
    return scheduled;
  }

  Duration _remainingCooldown(int chain) {
    final lastCompletedAt = _chainCompletedAt[chain];
    if (lastCompletedAt == null) {
      return Duration.zero;
    }
    final elapsed = DateTime.now().difference(lastCompletedAt);
    if (elapsed >= cooldown) {
      return Duration.zero;
    }
    return cooldown - elapsed;
  }

  String? _remember(String tid, String? url) {
    _resolved[tid] = url;
    _markDirty(tid, url);
    return url;
  }

  /// Loads the persisted cache once, before the first network resolve. The
  /// read is bounded by [warmTimeout]; a slow or broken store degrades to the
  /// network path instead of holding up the feed. Warmed entries never
  /// overwrite a value already resolved this session.
  Future<void> _ensureWarm() {
    if (cacheStore == null) {
      return Future<void>.value();
    }
    if (!_warmScheduled) {
      _warmScheduled = true;
      _warmFuture = _warm();
    }
    return _warmFuture!;
  }

  Future<void> _warm() async {
    try {
      final raw = await _withWarmTimeout(
        cacheStore!.readString(updatesCoverCacheKey.name),
      );
      _mergeWarmed(raw);
    } catch (_) {
      // Decorative cache: any failure falls through to the network path.
    }
  }

  Future<String?> _withWarmTimeout(Future<String?> read) {
    return Future.any<String?>(<Future<String?>>[
      read,
      _delay(warmTimeout).then<String?>((_) => null),
    ]);
  }

  void _mergeWarmed(String? raw) {
    if (raw == null || raw.isEmpty) {
      return;
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      return;
    }
    if (decoded is! Map<String, dynamic>) {
      return;
    }
    final now = DateTime.now();
    decoded.forEach((tid, value) {
      if (_resolved.containsKey(tid)) {
        return;
      }
      final entry = _CoverCacheEntry.fromJson(value);
      if (entry == null) {
        return;
      }
      if (now.difference(entry.savedAt) >= cacheTtl) {
        return;
      }
      _resolved[tid] = entry.url;
    });
  }

  void _markDirty(String tid, String? url) {
    if (cacheStore == null) {
      return;
    }
    _dirty[tid] = _CoverCacheEntry(url: url, savedAt: DateTime.now());
    _flushTimer ??= Timer(flushDelay, _flushWrites);
  }

  Future<void> _flushWrites() async {
    _flushTimer = null;
    if (_flushing || _dirty.isEmpty || cacheStore == null) {
      return;
    }
    _flushing = true;
    final batch = Map<String, _CoverCacheEntry>.of(_dirty);
    try {
      // Read the current blob and merge before writing so a slow or failed
      // warm can never cause this flush to clobber entries it did not load.
      final merged = _decodeDisk(
        await cacheStore!.readString(updatesCoverCacheKey.name),
      )..addAll(batch);
      _pruneAndCap(merged);
      await cacheStore!.writeString(
        updatesCoverCacheKey.name,
        _encodeDisk(merged),
      );
      // Only remove the keys actually written; entries added to _dirty during
      // the flush stay for the next round.
      batch.keys.forEach(_dirty.remove);
    } catch (_) {
      // Decorative cache: keep _dirty so the next flush retries.
    } finally {
      _flushing = false;
      if (_dirty.isNotEmpty) {
        _flushTimer ??= Timer(flushDelay, _flushWrites);
      }
    }
  }

  Map<String, _CoverCacheEntry> _decodeDisk(String? raw) {
    if (raw == null || raw.isEmpty) {
      return <String, _CoverCacheEntry>{};
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      return <String, _CoverCacheEntry>{};
    }
    if (decoded is! Map<String, dynamic>) {
      return <String, _CoverCacheEntry>{};
    }
    final result = <String, _CoverCacheEntry>{};
    decoded.forEach((tid, value) {
      final entry = _CoverCacheEntry.fromJson(value);
      if (entry != null) {
        result[tid] = entry;
      }
    });
    return result;
  }

  String _encodeDisk(Map<String, _CoverCacheEntry> entries) {
    return jsonEncode(
      entries.map(
        (tid, entry) => MapEntry<String, dynamic>(tid, <String, dynamic>{
          'u': entry.url,
          't': entry.savedAt.millisecondsSinceEpoch,
        }),
      ),
    );
  }

  void _pruneAndCap(Map<String, _CoverCacheEntry> merged) {
    final now = DateTime.now();
    merged.removeWhere((_, entry) => now.difference(entry.savedAt) >= cacheTtl);
    if (merged.length <= cacheMaxEntries) {
      return;
    }
    final sorted = merged.entries.toList()
      ..sort((a, b) => b.value.savedAt.compareTo(a.value.savedAt));
    final keep = sorted.take(cacheMaxEntries).map((entry) => entry.key).toSet();
    merged.removeWhere((tid, _) => !keep.contains(tid));
  }

  String? _firstPostImageUrl(ThreadDetailData data) {
    if (data.posts.isEmpty) {
      return null;
    }
    final images = _imageCollector.collect(data.posts.first);
    for (final url in images) {
      if (url.trim().isNotEmpty) {
        return url;
      }
    }
    return null;
  }
}

/// One persisted cover URL plus when it was resolved, so stale entries can be
/// dropped on warm instead of showing a cover the thread no longer has.
final class _CoverCacheEntry {
  const _CoverCacheEntry({required this.url, required this.savedAt});

  final String? url;
  final DateTime savedAt;

  static _CoverCacheEntry? fromJson(Object? value) {
    if (value is! Map<String, dynamic>) {
      return null;
    }
    final timestamp = value['t'];
    if (timestamp is! int) {
      return null;
    }
    final url = value['u'];
    if (url != null && url is! String) {
      return null;
    }
    return _CoverCacheEntry(
      url: url as String?,
      savedAt: DateTime.fromMillisecondsSinceEpoch(timestamp),
    );
  }
}
