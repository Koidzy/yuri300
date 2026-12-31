import 'package:yuri300/features/novel/data/models/novel_models.dart';

/// 单章正文的现场补抓能力。
///
/// 阅读页打开某章时，若本地正文缺失或仍是权限壳，引导服务会调用这里
/// 即时从来源抓取该章正文并落库，避免「全量同步未完成 → 章节加载不出」。
/// 这是同步 / hydration 主链的补充而非替换：只在本地读不到正文时触发，
/// 不复用批量同步的 staging / promote 路径（那会整本替换章节并改写
/// source state），而是单章直写正文表。
abstract interface class NovelChapterOnDemandFetchService {
  /// 抓取 [episode] 对应的章节正文并写入本地。
  ///
  /// 返回 true 表示正文已成功落库，调用方可重新读取；返回 false 表示
  /// 现场抓取失败（来源无内容、解析为空或仍是权限壳），调用方应回退到
  /// 既有的缺失态。抓取失败一律以 false 返回而不抛出，只有编程错误
  /// 才允许抛出。
  Future<bool> fetchAndPersistEpisode(NovelEpisodeItem episode);
}