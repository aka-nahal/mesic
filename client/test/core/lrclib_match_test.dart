// LRCLIB lookups for songs on the device: title/artist normalisation, request order and
// ranking of search results (the same rules as the server's crates/server/src/lyrics.rs).
import 'package:flutter_test/flutter_test.dart';
import 'package:mesic/core/local/local_library.dart';

LrclibRecord rec(String title, String artist, double secs, {bool synced = false}) => LrclibRecord(
  trackName: title,
  artistName: artist,
  albumName: 'Album',
  duration: secs,
  plainLyrics: 'words',
  syncedLyrics: synced ? '[00:01.00]words' : null,
);

void main() {
  test('titles lose decorations, keep real brackets', () {
    const cases = {
      'Come Together (Remastered 2009)': 'Come Together',
      'Come Together - 2009 Remaster': 'Come Together',
      'Bad Guy [Explicit]': 'Bad Guy',
      'Bad Guy (Live at Coachella 2019)': 'Bad Guy',
      'Thriller - Radio Edit': 'Thriller',
      'Stay (feat. Justin Bieber)': 'Stay',
      'Stay (with Justin Bieber)': 'Stay',
      'Stay ft. Justin Bieber': 'Stay',
      'Stay feat. Justin Bieber': 'Stay',
      'Song - Live / Remastered [Explicit] (feat. X)': 'Song',
      'Love Me Do \u2013 Mono': 'Love Me Do',
      "(I Can't Get No) Satisfaction": "(I Can't Get No) Satisfaction",
      "(Don't Fear) The Reaper": "(Don't Fear) The Reaper",
      'Live and Let Die': 'Live and Let Die',
      'Song (Instrumental)': 'Song (Instrumental)',
      'Hey - You': 'Hey - You',
      'Broken (bracket': 'Broken (bracket',
      '(Remastered)': '(Remastered)',
    };
    for (final e in cases.entries) {
      expect(lrclibNormalizeTitle(e.key), e.value, reason: e.key);
    }
  });

  test('primary artist and folding', () {
    expect(lrclibPrimaryArtist('Calvin Harris, Dua Lipa'), 'Calvin Harris');
    expect(lrclibPrimaryArtist('Simon & Garfunkel'), 'Simon');
    expect(lrclibPrimaryArtist('Drake feat. Rihanna'), 'Drake');
    expect(lrclibPrimaryArtist('Drake Ft. Rihanna'), 'Drake');
    expect(lrclibPrimaryArtist('Jack Ü x Diplo'), 'Jack Ü');
    expect(lrclibPrimaryArtist('A; B'), 'A');
    expect(lrclibPrimaryArtist('A / B'), 'A');
    expect(lrclibPrimaryArtist('AC/DC'), isNull);
    expect(lrclibPrimaryArtist('Adele'), isNull);
    expect(lrclibFold('Simon & Garfunkel'), 'simon and garfunkel');
    expect(lrclibFold("  Don't  Stop! "), 'don t stop');
  });

  test('request order: exact, normalised (full artist first), searches', () {
    final p = lrclibPlan(
      const LrclibQuery(
        title: 'Bridge over Troubled Water (Remastered)',
        artist: 'Simon & Garfunkel',
        album: 'Bridge (Deluxe Edition)',
        durationMs: 293000,
      ),
    );
    expect(p, const [
      LrclibStep(
        LrclibStepKind.get,
        'Bridge over Troubled Water (Remastered)',
        'Simon & Garfunkel',
        'Bridge (Deluxe Edition)',
      ),
      LrclibStep(LrclibStepKind.get, 'Bridge over Troubled Water', 'Simon & Garfunkel', 'Bridge'),
      LrclibStep(LrclibStepKind.get, 'Bridge over Troubled Water', 'Simon', 'Bridge'),
      LrclibStep(LrclibStepKind.search, 'Bridge over Troubled Water', 'Simon & Garfunkel'),
      LrclibStep(LrclibStepKind.search, 'Bridge over Troubled Water', 'Simon'),
      LrclibStep(LrclibStepKind.free, 'Bridge over Troubled Water Simon'),
    ]);
    expect(
      lrclibPlan(const LrclibQuery(title: 'Hello', artist: 'Adele', album: '25', durationMs: 295000)),
      hasLength(3),
    );
    expect(
      lrclibPlan(const LrclibQuery(title: 'Hello', artist: 'Adele')).where((s) => s.kind == LrclibStepKind.get),
      isEmpty,
    );
    expect(lrclibPlan(const LrclibQuery(title: 'Hello')), const [
      LrclibStep(LrclibStepKind.search, 'Hello'),
      LrclibStep(LrclibStepKind.free, 'Hello'),
    ]);
  });

  test('ranking: duration window, title/artist match, synced preferred', () {
    const want = LrclibQuery(title: 'Bad Guy (Explicit)', artist: 'Billie Eilish', album: 'Album', durationMs: 194000);
    expect(lrclibDurationOk(201, 194000), isTrue); // 4 % = 7.76 s
    expect(lrclibDurationOk(202, 194000), isFalse);
    expect(lrclibDurationOk(65, 60000), isTrue); // 5 s minimum
    expect(lrclibDurationOk(65.5, 60000), isFalse);
    expect(lrclibDurationOk(null, 194000) && lrclibDurationOk(10, 0), isTrue);

    for (final r in [
      rec('Bad Guy', 'Billie Eilish', 230, synced: true),
      rec('Good Guy', 'Billie Eilish', 194, synced: true),
      rec('Bad Guy', 'Someone Else', 194, synced: true),
      const LrclibRecord(trackName: 'Bad Guy', artistName: 'Billie Eilish', duration: 194, instrumental: true),
      const LrclibRecord(trackName: 'Bad Guy', artistName: 'Billie Eilish', duration: 194, plainLyrics: ' '),
    ]) {
      expect(lrclibScore(r, want), isNull, reason: r.trackName);
    }
    expect(
      lrclibRank([
        rec('Bad Guy', 'Billie Eilish', 194),
        rec('bad guy (Live)', 'Billie Eilish', 195, synced: true),
      ], want),
      1,
    );
    expect(
      lrclibRank([
        rec('Bad Guy', 'Billie Eilish & Justin Bieber', 194, synced: true),
        rec('Bad Guy', 'Billie Eilish', 194),
        rec('Bad Guy', 'Billie Eilish', 194),
      ], want),
      1,
    );
    const feat = LrclibQuery(title: 'Stay', artist: 'The Kid LAROI, Justin Bieber', durationMs: 141000);
    expect(lrclibRank([rec('Stay (with Justin Bieber)', 'The Kid LAROI', 141, synced: true)], feat), 0);
    expect(lrclibRank([rec('Stay Together', 'The Kid LAROI', 141, synced: true)], feat), 0);
    expect(lrclibRank(const [], feat), isNull);
  });

  test('records parse from LRCLIB JSON', () {
    final r = LrclibRecord.fromJson({
      'trackName': 'X',
      'artistName': 'Y',
      'albumName': null,
      'duration': 200,
      'instrumental': false,
      'plainLyrics': 'a',
      'syncedLyrics': null,
    });
    expect((r.trackName, r.albumName, r.duration, r.synced, r.plain), ('X', '', 200.0, null, 'a'));
  });
  test('close matches forgive typos and other credits, best first, one per id', () {
    expect(lrclibSimilarity('Bad Guy', 'bad guy!'), 1.0);
    expect(lrclibSimilarity('Bohemian Rhapsody', 'Bohemian Rapsody'), greaterThan(0.85));
    expect(lrclibSimilarity('Yesterday', 'Smells Like Teen Spirit'), lessThan(0.2));
    expect(lrclibSimilarity('', 'x'), 0);

    LrclibRecord withId(LrclibRecord r, int? id, [String? title]) => LrclibRecord(
      id: id,
      trackName: title ?? r.trackName,
      artistName: r.artistName,
      albumName: r.albumName,
      duration: r.duration,
      plainLyrics: r.plainLyrics,
      syncedLyrics: r.syncedLyrics,
    );
    final typo = withId(rec('Bohemian Rhapsody', 'Queen', 355, synced: true), 1);
    const q = LrclibQuery(title: 'Bohemain Rhapsody', artist: 'Queen', durationMs: 354000);
    expect(lrclibScore(typo, q), isNull, reason: 'too far for the automatic lookup');
    expect(lrclibMatchScore(typo, q), greaterThan(0.85));
    final cover = withId(rec('Bohemian Rhapsody', 'Queen & Some Band', 420), 2);
    final other = withId(rec('Radio Ga Ga', 'Queen', 354, synced: true), 3);
    final m = lrclibRankMatches([
      cover,
      other,
      typo,
      withId(typo, 1, 'Bohemian Rhapsody (Live)'),
      withId(typo, null),
    ], q);
    expect([for (final x in m) x.lrclibId], [1, 2]);
    expect(m[0].preview, ['words']);
    expect(m[0].durationMs, 355000);
    expect(m[0].synced && !m[1].synced, isTrue);
    expect(m[0].text, '[00:01.00]words');

    expect(lrclibMatchPlan(q), const [
      LrclibStep(LrclibStepKind.search, 'Bohemain Rhapsody'),
      LrclibStep(LrclibStepKind.free, 'Bohemain Rhapsody Queen'),
      LrclibStep(LrclibStepKind.free, 'Queen'),
      LrclibStep(LrclibStepKind.free, 'Bohemain Rhapsody'),
    ]);
  });
}
