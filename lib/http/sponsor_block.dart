import 'dart:convert';

import 'package:PiliPlus/http/init.dart';
import 'package:PiliPlus/http/loading_state.dart';
import 'package:PiliPlus/http/sponsor_block_api.dart';
import 'package:PiliPlus/models/common/sponsor_block/post_segment_model.dart';
import 'package:PiliPlus/models/common/sponsor_block/segment_type.dart';
import 'package:PiliPlus/models_new/sponsor_block/segment_item.dart';
import 'package:PiliPlus/models_new/sponsor_block/user_info.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';

/// https://github.com/yingluom/BilibiliSponsorBlock
///
/// 上游 bsbsb.top / bsbsb.cc 服务已停止维护，这里改为对接社区版服务端：
/// - 时间单位为秒，查询返回 `startTime` / `endTime`；
/// - 身份改为 UUID 安装令牌，统一放在请求体的 `token` 字段；
/// - 搬运绑定改为按 bvid 的 SHA-256 前缀索引。
abstract final class SponsorBlock {
  static String get blockServer => Pref.blockServer;

  static final options = Options(
    followRedirects: true,
    validateStatus: (status) => true,
    extra: {Request.http11Key: true},
  );

  static Error getErrMsg(Response res) {
    final data = res.data;
    String? detail;
    if (data is Map) {
      final error = data['error'];
      if (error is String && error.isNotEmpty) {
        detail = _errorText(error);
      }
    } else if (data is String && data.isNotEmpty && data.length < 200) {
      detail = data;
    }

    String statusMessage = switch (res.statusCode) {
      200 => '意料之外的响应',
      400 => '参数错误',
      403 => '被自动审核机制拒绝',
      404 => '未找到数据',
      405 => '重复操作',
      409 => '重复提交',
      422 => '来源或时长不匹配',
      429 => '提交太快（触发速率控制）',
      500 => '服务器无法获取信息',
      503 => '服务器暂时不可用',
      -1 => data is Map && data['message'] != null
          ? data['message'].toString()
          : '网络请求失败',
      _ => res.statusMessage ?? res.statusCode.toString(),
    };

    if (detail != null) {
      statusMessage = '$statusMessage：$detail';
    }
    return Error(statusMessage, code: res.statusCode);
  }

  static String _errorText(String error) => switch (error) {
    'invalid_install_token' => '用户ID格式无效，请重新生成',
    'invalid_video' => '视频参数无效',
    'invalid_submission' => '提交的片段格式错误',
    'invalid_segment' => '片段起止时间无效',
    'duplicate_in_request' => '提交的片段存在重复',
    'invalid_binding' => '搬运视频绑定信息无效',
    'invalid_target' => '片段不存在或已失效',
    'invalid_vote' => '投票无效',
    'duplicate_vote' => '已经投过票了',
    'source_or_duration_mismatch' => '视频来源或时长不匹配',
    'no_matching_segments' => '未找到匹配的片段',
    'community_disabled' => '服务器未启用社区功能',
    'binding_not_found' => '未找到绑定记录',
    'invalid_body' => '请求格式错误',
    'invalid_year' => '年份参数无效',
    'unsupported_operation' => '服务器不支持该操作',
    'daily_capacity' => '今日操作次数已达上限',
    _ => error,
  };

  static String _api(String url) => '$blockServer/api/$url';

  static Future<Response> _getSegments(
    String bvid,
    int cid, {
    String? source,
    int? duration,
  }) => Request().get(
    _api(SponsorBlockApi.segments),
    queryParameters: {
      'bv': bvid,
      'cid': cid.toString(),
      if (source != null && duration != null) ...{
        'source': source,
        'duration': duration,
      },
    },
    options: options,
  );

  /// [duration] 为视频时长（秒），用于合并已绑定搬运视频的片段
  static Future<LoadingState<List<SegmentItemModel>>> getSkipSegments({
    required String bvid,
    required int cid,
    int? duration,
  }) async {
    var res = await _getSegments(bvid, cid);

    // 本地暂无片段时，尝试合并已绑定的 YouTube 搬运视频片段
    if (res.statusCode == 200 &&
        res.data is List &&
        (res.data as List).isEmpty &&
        duration != null &&
        duration > 0) {
      final source = await _getPortSource(bvid: bvid, cid: cid);
      if (source != null) {
        res = await _getSegments(
          bvid,
          cid,
          source: source,
          duration: duration,
        );
      }
    }

    if (res.statusCode == 200) {
      if (res.data case final List list) {
        return Success(
          list.map((i) => SegmentItemModel.fromCommunityJson(i)).toList(),
        );
      }
    }
    return getErrMsg(res);
  }

  static Future<LoadingState<void>> voteOnSponsorTime({
    required String uuid,
    int? type,
    SegmentType? category,
  }) async {
    assert((type == null) != (category == null));
    final res = await Request().post(
      _api(SponsorBlockApi.voteOnSponsorTime),
      data: {
        'token': Pref.blockUserID,
        'UUID': uuid,
        'type': ?type,
        'category': ?category?.name,
      },
      options: options,
    );
    return res.statusCode == 200 ? const Success(null) : getErrMsg(res);
  }

  static Future<LoadingState<void>> viewedVideoSponsorTime(String uuid) async {
    final res = await Request().post(
      _api(SponsorBlockApi.viewedVideoSponsorTime),
      data: {'UUID': uuid},
      options: options,
    );
    return res.statusCode == 200 ? const Success(null) : getErrMsg(res);
  }

  static Future<LoadingState<void>> readyStatus() async {
    final res = await Request().get(
      _api(SponsorBlockApi.ready),
      options: options,
    );
    if (res.statusCode == 200 &&
        res.data is Map &&
        (res.data as Map)['ready'] == true) {
      return const Success(null);
    }
    return getErrMsg(res);
  }

  static Future<LoadingState<UserInfo>> userInfo() async {
    final res = await Request().post(
      _api(SponsorBlockApi.contributionStats),
      data: {
        'token': Pref.blockUserID,
        'year': DateTime.now().year,
      },
      options: options,
    );
    if (res.statusCode == 200) {
      if (res.data case final Map<String, dynamic> data) {
        return Success(UserInfo.fromCommunityStats(data));
      }
    }
    return getErrMsg(res);
  }

  static Future<LoadingState<List<SegmentItemModel>>> postSkipSegments({
    required String bvid,
    required int cid,
    required double videoDuration,
    required List<PostSegmentModel> segments,
  }) async {
    if (segments.isEmpty || segments.length > 5) {
      return const Error('每次最多提交5个片段');
    }
    final res = await Request().post(
      _api(SponsorBlockApi.skipSegments),
      data: {
        'token': Pref.blockUserID,
        'videoID': bvid,
        'cid': cid.toString(),
        'videoDuration': videoDuration,
        'segments': segments
            .map(
              (item) => {
                'segment': [item.segment.first, item.segment.second],
                'category': item.category.name,
                'actionType': item.actionType.name,
              },
            )
            .toList(),
      },
      options: options,
    );

    if (res.statusCode == 200) {
      if (res.data case final List list) {
        return Success(list.map((i) => SegmentItemModel.fromJson(i)).toList());
      }
    }
    return getErrMsg(res);
  }

  /// 服务端按 BVID 的 SHA-256 前 4 位建立索引
  /// {
  ///   "bvID": string,     // B站视频BVID
  ///   "cid": string,      // 视频CID
  ///   "ytbID": string,    // YouTube视频ID
  ///   "UUID": string,     // 绑定记录的UUID（不是视频中片段的UUID，是绑定记录本身的UUID）
  ///   "votes": int,       // 绑定记录的投票数
  ///   "locked": int,      // 绑定记录是否锁定
  /// }
  /// TODO: show port video info dialog
  static Future<LoadingState<String>> getPortVideo({
    required String bvid,
    required int cid,
  }) async {
    final ytbId = await _getPortSource(bvid: bvid, cid: cid);
    if (ytbId != null) {
      return Success(ytbId);
    }
    return const Error('未绑定搬运视频', code: 404);
  }

  static Future<String?> _getPortSource({
    required String bvid,
    required int cid,
  }) async {
    try {
      final prefix = sha256.convert(utf8.encode(bvid)).toString().substring(
        0,
        4,
      );
      final res = await Request().get(
        _api('${SponsorBlockApi.portVideo}/$prefix'),
        options: options,
      );
      if (res.statusCode == 200) {
        if (res.data case final List list) {
          for (final item in list) {
            if (item is Map &&
                item['bvID'] == bvid &&
                item['cid'].toString() == cid.toString()) {
              if (item['ytbID'] case final String ytbId) {
                return ytbId;
              }
            }
          }
        }
      }
    } catch (_) {}
    return null;
  }

  static Future<LoadingState<String>> postPortVideo({
    required String bvid,
    required int cid,
    required String ytbId,
    required int videoDuration,
  }) async {
    final res = await Request().post(
      _api(SponsorBlockApi.portVideo),
      data: {
        'token': Pref.blockUserID,
        'bvID': bvid,
        'cid': cid.toString(),
        'ytbID': ytbId,
        'biliDuration': videoDuration,
        // 服务端要求简介中解析出的来源与原片 ID 一致
        'pageSource': ytbId,
      },
      options: options,
    );

    if (res.statusCode == 200) {
      if (res.data case final Map<String, dynamic> data) {
        if (data['UUID'] case final String uuid) {
          return Success(uuid);
        }
      }
    }
    return getErrMsg(res);
  }
}
