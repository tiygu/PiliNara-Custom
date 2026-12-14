import 'package:PiliPlus/models/common/sponsor_block/action_type.dart';
import 'package:PiliPlus/models_new/sponsor_block/segment_item.dart';
import 'package:PiliPlus/models_new/sponsor_block/user_info.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('SegmentItemModel.fromCommunityJson', () {
    test('converts seconds to milliseconds', () {
      final item = SegmentItemModel.fromCommunityJson({
        'category': 'sponsor',
        'actionType': 'skip',
        'startTime': 12.5,
        'endTime': 30,
        'UUID': 'abc',
      });

      expect(item.category, 'sponsor');
      expect(item.actionType, ActionType.skip.name);
      expect(item.segment, [12500, 30000]);
      expect(item.uuid, 'abc');
      // 社区版接口不返回 videoDuration
      expect(item.videoDuration, isNull);
    });

    test('falls back to skip action type and empty uuid', () {
      final item = SegmentItemModel.fromCommunityJson({
        'category': 'intro',
        'startTime': 0,
        'endTime': 3,
      });

      expect(item.actionType, ActionType.skip.name);
      expect(item.segment, [0, 3000]);
      expect(item.uuid, isEmpty);
    });
  });

  group('UserInfo.fromCommunityStats', () {
    test('maps lifetime stats', () {
      final info = UserInfo.fromCommunityStats({
        'lifetime': {'submissions': 3, 'skips': 42, 'savedMs': 120000},
      });

      expect(info.segmentCount, 3);
      expect(info.viewCount, 42);
      expect(info.minutesSaved, 2.0);
    });

    test('uses zeroes when lifetime is missing', () {
      final info = UserInfo.fromCommunityStats({'year': 2026});

      expect(info.segmentCount, 0);
      expect(info.viewCount, 0);
      expect(info.minutesSaved, 0);
    });
  });
}
