// Friend activity: what your friends (people whose friend request you accepted, or who accepted
// yours: friends/friend_requests.dart) who turned on "Share what I'm playing" play. The server
// refuses the list (403) while your own sharing is off.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/api/api_error.dart';
import '../../../core/auth/session.dart';
import '../../../core/models/models.dart';

/// `null` = sharing is off (so friends are hidden).
@immutable
class FriendsFeed {
  const FriendsFeed({required this.sharing, this.now = const [], this.recent = const []});
  final bool sharing;

  /// Playing right now, most recent first.
  final List<FriendActivity> now;

  /// Played in the last 15 minutes.
  final List<FriendActivity> recent;

  bool get isEmpty => now.isEmpty && recent.isEmpty;

  /// Splits the server list; one entry per person (their latest).
  factory FriendsFeed.from(List<FriendActivity> all) {
    final seen = <Id>{};
    final latest = [...all]..sort((a, b) => b.at.compareTo(a.at));
    final unique = [
      for (final a in latest)
        if (seen.add(a.userId)) a,
    ];
    return FriendsFeed(
      sharing: true,
      now: [
        for (final a in unique)
          if (a.playingNow) a,
      ],
      recent: [
        for (final a in unique)
          if (!a.playingNow) a,
      ],
    );
  }
}

/// The 403 the server sends while your own sharing is off.
bool sharingOff(Object e) => e is ForbiddenException;

final friendsFeedProvider = FutureProvider.autoDispose<FriendsFeed>((ref) async {
  final api = ref.watch(apiProvider);
  try {
    return FriendsFeed.from(await api.friendsActivity());
  } on ForbiddenException {
    return const FriendsFeed(sharing: false);
  }
});

/// Your own "Share what I'm playing" switch.
final privacyProvider = AsyncNotifierProvider.autoDispose<PrivacyNotifier, PrivacySettings>(PrivacyNotifier.new);

class PrivacyNotifier extends AsyncNotifier<PrivacySettings> {
  @override
  Future<PrivacySettings> build() => ref.watch(apiProvider).privacy();

  Future<void> setSharing(bool on) async {
    final prev = state.value;
    state = AsyncData(PrivacySettings(shareActivity: on));
    try {
      state = AsyncData(await ref.read(apiProvider).setPrivacy(PrivacySettings(shareActivity: on)));
      ref.invalidate(friendsFeedProvider);
    } catch (e) {
      if (prev != null) state = AsyncData(prev);
      rethrow;
    }
  }
}
