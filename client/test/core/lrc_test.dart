// LRC parsing on the device (local songs) and word stamps in the server's lines.
import 'package:flutter_test/flutter_test.dart';
import 'package:mesic/core/models/models.dart';

void main() {
  test('line stamps, several per line, offset, metadata tags and sorting', () {
    final l = Lyrics.parseLrc(
      '[ar:Someone]\n[offset:500]\n[00:10.00][00:30.00]Chorus\n[00:01.50]Verse\n\n',
      source: 'sidecar',
    );
    expect(l.synced, isTrue);
    expect(l.source, 'sidecar');
    expect([for (final x in l.lines) (x.timeMs, x.text)], [(1000, 'Verse'), (9500, 'Chorus'), (29500, 'Chorus')]);
  });

  test('text without stamps is unsynced', () {
    final l = Lyrics.parseLrc('One\r\nTwo\n[ti:Title]');
    expect(l.synced, isFalse);
    expect(l.lines.map((x) => x.text), ['One', 'Two']);
  });

  test('enhanced LRC: words with their own times, clean text', () {
    final l = Lyrics.parseLrc('[00:12.00]<00:12.00>Hold <00:12.40>on <00:13.10>tight<00:14.00>');
    final line = l.lines.single;
    expect(line.text, 'Hold on tight');
    expect(l.wordSynced, isTrue);
    expect([for (final w in line.words) (w.timeMs, w.text)], [(12000, 'Hold '), (12400, 'on '), (13100, 'tight')]);
  });

  test("the server's lines keep word stamps in the text: they are taken out", () {
    final line = LyricLine.fromJson({'time_ms': 2000, 'text': 'Hey <00:02.50>you'});
    expect(line.text, 'Hey you');
    expect([for (final w in line.words) (w.timeMs, w.text)], [(2000, 'Hey '), (2500, 'you')]);
    final plain = LyricLine.fromJson({'time_ms': 1, 'text': 'No stamps <here>'});
    expect(plain.text, 'No stamps <here>');
    expect(plain.wordSynced, isFalse);
  });

  test('local cover ids', () {
    expect(localCoverPath('local:/a/b.jpg'), '/a/b.jpg');
    expect(localCoverPath('abc123'), isNull);
    expect(localCoverPath(null), isNull);
  });
}
