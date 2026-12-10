import 'package:flutter_test/flutter_test.dart';
import 'package:mesic/core/api/server_url.dart';
import 'package:mesic/core/models/models.dart';

import '../helpers.dart';

void main() {
  group('Track', () {
    test('parses the server shape and round-trips through toJson', () {
      final t = Track.fromJson(trackJson(3));
      expect(t.id, 3);
      expect(t.title, 'Track 3');
      expect(t.albumId, 1);
      expect(t.duration, const Duration(seconds: 200));
      expect(t.gainDb, -3.5);
      expect(Track.fromJson(t.toJson()).toJson(), t.toJson());
    });

    test('tolerates missing optional fields and numeric strings', () {
      final t = Track.fromJson({
        'id': '9',
        'title': 'x',
        'artist_id': 1,
        'artist': 'a',
        'album_id': 2,
        'album': 'b',
        'duration_ms': 1000.0,
      });
      expect(t.id, 9);
      expect(t.coverId, isNull);
      expect(t.trackNo, isNull);
      expect(t.liked, isFalse);
      expect(t.durationMs, 1000);
    });
  });

  test('HomeSection keeps known item kinds and drops unknown ones', () {
    final s = HomeSection.fromJson({
      'id': 'new_in_library',
      'title': 'New in library',
      'items': [
        {'kind': 'album', ...albumJson(5)},
        {'kind': 'hologram', 'id': 1},
        {'kind': 'track', ...trackJson(2)},
      ],
    });
    expect(s.items, hasLength(2));
    expect(s.items.first, isA<AlbumItem>());
    expect((s.items.first as AlbumItem).album.coverId, 'cover5');
    expect(s.items.last, isA<TrackItem>());
  });

  test('StreamUrl expiry margin', () {
    final now = DateTime.fromMillisecondsSinceEpoch(1000000 * 1000);
    final u = StreamUrl.fromJson({'url': '/api/v1/stream/1?sig=x', 'expires_at': 1000000 + 600});
    expect(u.expiresSoon(now: now), isFalse);
    expect(u.expiresSoon(now: now.add(const Duration(seconds: 580))), isTrue);
  });

  test('TokenPair carries the user', () {
    final t = TokenPair.fromJson(tokensJson());
    expect(t.accessToken, 'a1');
    expect(t.user.username, 'admin');
    expect(t.user.isAdmin, isTrue);
    expect(TokenPair.fromJson(t.toJson()).refreshToken, 'r1');
  });

  test('Tier wire names', () {
    expect(Tier.values.map((t) => t.wire), ['low', 'normal', 'high', 'original']);
    expect(Tier.tryParse('high'), Tier.high);
    expect(Tier.tryParse('ultra'), isNull);
    expect(TierChoice.parse('nope'), TierChoice.auto);
  });

  group('parseServerUrl', () {
    Uri ok(String s) => (parseServerUrl(s) as ValidServerUrl).uri;

    test('adds http for LAN addresses and https for public hosts', () {
      expect(ok('192.168.1.20:8080').toString(), 'http://192.168.1.20:8080/');
      expect(ok('localhost:8080').toString(), 'http://localhost:8080/');
      expect(ok('music.example.com').toString(), 'https://music.example.com/');
    });

    test('strips pasted app paths', () {
      expect(ok('http://host:8080/api/v1/').toString(), 'http://host:8080/');
      expect(ok('https://m.example.com/sub/login').toString(), 'https://m.example.com/sub/');
    });

    test('rejects garbage', () {
      expect(parseServerUrl(''), isA<InvalidServerUrl>());
      expect(parseServerUrl('ftp://x'), isA<InvalidServerUrl>());
    });
  });
}
