abstract final class SponsorBlockApi {
  /// 查询片段：GET /api/segments?bv=&cid=[&source=&duration=]
  static const String segments = 'segments';

  /// 提交片段：POST /api/skipSegments
  static const String skipSegments = 'skipSegments';

  static const String voteOnSponsorTime = 'voteOnSponsorTime';
  static const String viewedVideoSponsorTime = 'viewedVideoSponsorTime';

  /// 搬运绑定：GET /api/portVideo/{bvid sha256 前4位}、POST /api/portVideo
  static const String portVideo = 'portVideo';

  /// 贡献统计：POST /api/contributionStats
  static const String contributionStats = 'contributionStats';

  /// 服务可用性：GET /api/ready
  static const String ready = 'ready';
}
