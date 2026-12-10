// Friends and friend requests (crates/server/src/social/friends.rs): send a request by
// username, accept, decline, cancel, unfriend. Two people are friends (and see each other's
// activity) only once a request was accepted. The server pushes `friend_update` over the
// socket, so both sides refresh without a reload.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/api/api_error.dart';
import '../../../core/api/mesic_api.dart';
import '../../../core/auth/session.dart';
import '../../../core/models/json.dart';
import '../../../core/models/models.dart';
import '../../../core/realtime/realtime_providers.dart';
import 'friends_state.dart';

/// Another person in the friends lists.
@immutable
class FriendEntry {
  const FriendEntry({required this.userId, required this.username, required this.since});
  final Id userId;
  final String username;

  /// Unix seconds: when the request was sent (requests) or accepted (friends).
  final int since;

  factory FriendEntry.fromJson(Json j) =>
      FriendEntry(userId: asInt(j['user_id']), username: asString(j['username']), since: asInt(j['since']));
}

/// `GET friends`: friends plus the requests waiting on either side.
@immutable
class FriendsOverview {
  const FriendsOverview({this.friends = const [], this.incoming = const [], this.outgoing = const []});
  final List<FriendEntry> friends;

  /// Requests to you (newest first).
  final List<FriendEntry> incoming;

  /// Requests you sent that wait for an answer (newest first).
  final List<FriendEntry> outgoing;

  factory FriendsOverview.fromJson(Json j) => FriendsOverview(
    friends: asList(j['friends'], FriendEntry.fromJson),
    incoming: asList(j['incoming'], FriendEntry.fromJson),
    outgoing: asList(j['outgoing'], FriendEntry.fromJson),
  );

  FriendsOverview copyWith({List<FriendEntry>? friends, List<FriendEntry>? incoming, List<FriendEntry>? outgoing}) =>
      FriendsOverview(
        friends: friends ?? this.friends,
        incoming: incoming ?? this.incoming,
        outgoing: outgoing ?? this.outgoing,
      );

  /// Without [userId] in any list.
  FriendsOverview without(Id userId) => FriendsOverview(
    friends: [...friends.where((f) => f.userId != userId)],
    incoming: [...incoming.where((f) => f.userId != userId)],
    outgoing: [...outgoing.where((f) => f.userId != userId)],
  );
}

/// What sending a request did: it waits for an answer, or they had asked you first and you
/// are friends now.
enum FriendRequestOutcome { pending, accepted }

extension FriendsApi on MesicApi {
  Future<FriendsOverview> friendsOverview() =>
      request('GET', 'friends', parse: (o) => FriendsOverview.fromJson(asJson(o)));

  Future<(FriendRequestOutcome, FriendEntry)> sendFriendRequest(String username) => request(
    'POST',
    'friends/requests',
    body: {'username': username.trim()},
    parse: (o) {
      final j = asJson(o);
      final outcome = j['status'] == 'accepted' ? FriendRequestOutcome.accepted : FriendRequestOutcome.pending;
      return (outcome, FriendEntry.fromJson(asJson(j['user'])));
    },
  );

  Future<void> acceptFriendRequest(Id from) => request<void>('POST', 'friends/requests/$from/accept', parse: (_) {});

  Future<void> declineFriendRequest(Id from) => request<void>('POST', 'friends/requests/$from/decline', parse: (_) {});

  Future<void> cancelFriendRequest(Id to) => request<void>('DELETE', 'friends/requests/$to', parse: (_) {});

  Future<void> unfriend(Id userId) => request<void>('DELETE', 'friends/$userId', parse: (_) {});
}

/// The user-facing message of a failed friends action.
String friendErrorText(Object e) => switch (e) {
  ServerException(serverMessage: 'unknown user') => 'No one on this server goes by that name.',
  ServerException(serverMessage: "You can't add yourself") => 'That’s you. Try someone else’s username.',
  ServerException(serverMessage: 'You can\'t send this person another request yet') =>
    'You can’t send them another request yet. Try again in a few days.',
  RateLimitedException() => 'That’s a lot of requests. Wait a minute and try again.',
  NotFoundException() => 'That request isn’t there anymore.',
  ApiException(:final serverMessage?) when e is ServerException => '$serverMessage.',
  ApiException(:final message) => message,
  _ => 'Something went wrong. Try again.',
};

final friendsOverviewProvider = AsyncNotifierProvider<FriendsController, FriendsOverview>(FriendsController.new);

/// Requests waiting for your answer (the badge on Friends).
final incomingFriendRequestsProvider = Provider<int>(
  (ref) => ref.watch(friendsOverviewProvider.select((v) => v.value?.incoming.length ?? 0)),
);

class FriendsController extends AsyncNotifier<FriendsOverview> {
  MesicApi get _api => ref.read(apiProvider);

  @override
  Future<FriendsOverview> build() async {
    final api = ref.watch(apiProvider);
    // Pushed changes (and reconnects, which may have missed some) refresh the lists.
    ref.listen(realtimeMessagesProvider, (_, next) {
      if (next case AsyncData(value: FriendUpdateMsg() || WelcomeMsg())) unawaited(refresh());
      if (next case AsyncData(value: FriendUpdateMsg())) ref.invalidate(friendsFeedProvider);
    });
    return api.friendsOverview();
  }

  /// Reloads in place (the old lists stay on screen meanwhile).
  Future<void> refresh() async {
    try {
      final fresh = await _api.friendsOverview();
      if (ref.mounted) state = AsyncData(fresh);
    } catch (e, s) {
      if (ref.mounted && !state.hasValue) state = AsyncError(e, s);
    }
  }

  Future<T> _change<T>(Future<T> Function() call, {FriendsOverview Function(FriendsOverview)? optimistic}) async {
    final prev = state.value;
    if (prev != null && optimistic != null) state = AsyncData(optimistic(prev));
    try {
      final r = await call();
      await refresh();
      return r;
    } catch (_) {
      if (prev != null && ref.mounted) state = AsyncData(prev);
      rethrow;
    }
  }

  /// Sends a request to [username]; throws ApiException (see [friendErrorText]).
  Future<FriendRequestOutcome> send(String username) async {
    final (outcome, _) = await _change(() => _api.sendFriendRequest(username));
    if (outcome == FriendRequestOutcome.accepted) ref.invalidate(friendsFeedProvider);
    return outcome;
  }

  Future<void> accept(FriendEntry from) async {
    await _change(
      () => _api.acceptFriendRequest(from.userId),
      optimistic: (o) => o.without(from.userId).copyWith(friends: [...o.friends, from]),
    );
    ref.invalidate(friendsFeedProvider);
  }

  Future<void> decline(FriendEntry from) =>
      _change(() => _api.declineFriendRequest(from.userId), optimistic: (o) => o.without(from.userId));

  Future<void> cancel(FriendEntry to) =>
      _change(() => _api.cancelFriendRequest(to.userId), optimistic: (o) => o.without(to.userId));

  Future<void> unfriend(FriendEntry friend) async {
    await _change(() => _api.unfriend(friend.userId), optimistic: (o) => o.without(friend.userId));
    ref.invalidate(friendsFeedProvider);
  }
}
