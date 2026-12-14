import 'package:PiliPlus/utils/duration_utils.dart';
import 'package:PiliPlus/utils/num_utils.dart';

class UserInfo {
  final int viewCount;
  final double minutesSaved;
  final int segmentCount;

  const UserInfo({
    required this.viewCount,
    required this.minutesSaved,
    required this.segmentCount,
  });

  factory UserInfo.fromJson(Map<String, dynamic> json) => UserInfo(
    viewCount: json['viewCount'],
    minutesSaved: (json['minutesSaved'] as num).toDouble(),
    segmentCount: json['segmentCount'],
  );

  /// 社区版 contributionStats 接口
  factory UserInfo.fromCommunityStats(Map<String, dynamic> json) {
    final lifetime = json['lifetime'];
    final data = lifetime is Map ? lifetime : const {};
    return UserInfo(
      viewCount: (data['skips'] as num?)?.toInt() ?? 0,
      minutesSaved: ((data['savedMs'] as num?) ?? 0) / 60000,
      segmentCount: (data['submissions'] as num?)?.toInt() ?? 0,
    );
  }

  @override
  String toString() {
    String minutes = DurationUtils.formatTimeDuration(
      Duration(minutes: minutesSaved.round()),
    );
    if (minutes.isEmpty) {
      minutes = '0分钟';
    }
    return ('您提交了 ${NumUtils.formatPositiveDecimal(segmentCount)} 片段\n'
        '您为大家节省了 ${NumUtils.formatPositiveDecimal(viewCount)} 片段\n'
        '($minutes 的生命)');
  }
}
