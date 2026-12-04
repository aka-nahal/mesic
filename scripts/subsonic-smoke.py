#!/usr/bin/env python3
"""Smoke test of Mesic's /rest (OpenSubsonic) API with a third-party client library.

    pip install py-opensonic
    python3 scripts/subsonic-smoke.py --url http://127.0.0.1:8080 --user admin --password secret

Needs a running server with a scanned library (scripts/gen-test-library.sh) and an admin account.
Exercises: legacy auth (p=enc:), token auth (t+s, after setting a Subsonic app password through
POST /api/v1/me/subsonic-password), apiKey auth, browsing, search, streaming with Range,
download, cover art, stars, scrobbles, playlists and XML output. Exits non-zero on failure.
"""
import argparse
import asyncio
import json
import sys
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ET

from libopensonic import AsyncConnection

CHECKS = 0


def check(cond, what):
    global CHECKS
    if not cond:
        print(f"FAIL: {what}")
        sys.exit(1)
    CHECKS += 1
    print(f"ok   {what}")


def http_json(url, body=None, token=None):
    req = urllib.request.Request(url, data=json.dumps(body).encode() if body is not None else None)
    req.add_header("Content-Type", "application/json")
    if token:
        req.add_header("Authorization", f"Bearer {token}")
    with urllib.request.urlopen(req, timeout=30) as r:
        return json.loads(r.read() or b"null")


def connect(base, port, **kw):
    return AsyncConnection(base, port=port, app_name="mesic-smoke", **kw)


async def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--url", default="http://127.0.0.1:8080")
    ap.add_argument("--user", default="admin")
    ap.add_argument("--password", required=True)
    a = ap.parse_args()
    u = urllib.parse.urlsplit(a.url)
    base, port = f"{u.scheme}://{u.hostname}", u.port or (443 if u.scheme == "https" else 80)

    # 1. Legacy auth with the account password (p=enc:hex, POST form).
    legacy = connect(base, port, username=a.user, password=a.password, legacy_auth=True)
    check(await legacy.ping(), "ping (u+p enc:)")
    check((await legacy.get_license()).valid, "getLicense")
    # libopensonic's get_music_folders() mis-parses the spec shape {"musicFolders": {"musicFolder": [..]}}.
    mf = await legacy._handle_info_res(await legacy._do_request("getMusicFolders"))
    check(len(mf["musicFolders"]["musicFolder"]) >= 1, "getMusicFolders")
    exts = {e.name for e in await legacy.get_open_subsonic_extensions()}
    check({"formPost", "songLyrics", "apiKeyAuthentication"} <= exts, f"getOpenSubsonicExtensions {sorted(exts)}")
    await legacy.cleanup()

    # 2. Subsonic app password via the JSON API, then token auth (t+s, the client default).
    tok = http_json(f"{a.url}/api/v1/auth/login",
                    {"username": a.user, "password": a.password, "device_name": "subsonic-smoke"})
    app_pw = http_json(f"{a.url}/api/v1/me/subsonic-password", {}, tok["access_token"])["password"]
    check(len(app_pw) >= 16, "generated Subsonic app password")
    c = connect(base, port, username=a.user, password=app_pw)
    check(await c.ping(), "ping (u+t+s)")
    bad = connect(base, port, username=a.user, password="wrong-password")
    try:
        await bad.ping()
        check(False, "bad token rejected")
    except Exception as e:  # libopensonic raises the error class for code 40
        check("40" in repr(type(e)) or "Wrong" in str(e) or "Credential" in type(e).__name__, f"bad token rejected ({type(e).__name__})")
    await bad.cleanup()

    # 3. Browse.
    artists = await c.get_artists()
    all_artists = [ar for idx in artists.index for ar in (idx.artist or [])]
    check(len(all_artists) > 0, f"getArtists ({len(all_artists)} artists)")
    artist = await c.get_artist(all_artists[0].id)
    check(artist.album and len(artist.album) > 0, f"getArtist {artist.name}")
    album = await c.get_album(artist.album[0].id)
    check(album.song and len(album.song) > 0, f"getAlbum {album.name} ({len(album.song)} songs)")
    song = album.song[0]
    check((await c.get_song(song.id)).title == song.title, f"getSong {song.title}")
    idx = await c.get_indexes()
    check(len(idx.index) > 0, "getIndexes")
    d = await c.get_music_directory(artist.id)
    check(d.child and d.child[0].is_dir, "getMusicDirectory")
    for t in ["random", "newest", "alphabeticalByName", "alphabeticalByArtist", "frequent", "recent", "starred"]:
        await c.get_album_list2(t, size=5)
    check(len(await c.get_album_list2("newest", size=5)) > 0, "getAlbumList2 (all types)")
    check(len(await c.get_album_list2("byYear", size=50, from_year=1900, to_year=2100)) > 0, "getAlbumList2 byYear")
    genres = await c.get_genres()
    check(len(genres) > 0, f"getGenres ({len(genres)})")
    check(len(await c.get_album_list2("byGenre", genre=genres[0].value)) > 0, "getAlbumList2 byGenre")
    check(len(await c.get_random_songs(size=5)) > 0, "getRandomSongs")

    # 4. Search (word from a song title; empty query lists everything).
    word = song.title.split()[0]
    res = await c.search3(word)
    check(any(s.id == song.id for s in (res.song or [])), f"search3 '{word}'")
    res = await c.search3('""', artist_count=500, album_count=500, song_count=500)
    check(len(res.song or []) >= len(album.song), f"search3 empty query ({len(res.song or [])} songs)")

    # 5. Stream with Range, download, cover art.
    r = await c.stream(song.id, byte_range="bytes=0-")
    full = await r.read()
    check(r.status in (200, 206) and len(full) > 1000, f"stream ({len(full)} bytes, {r.headers.get('Content-Type')})")
    r = await c.stream(song.id, byte_range="bytes=1000-")
    part = await r.read()
    check(r.status == 206 and part == full[1000:], f"stream Range 206 ({r.headers.get('Content-Range')})")
    r = await c.stream(song.id, max_bit_rate=96)
    low = await r.read()
    check(r.status == 200 and 0 < len(low) < len(full) * 2, f"stream maxBitRate=96 ({len(low)} bytes)")
    r = await c.download(song.id)
    dl = await r.read()
    check(r.status == 200 and len(dl) > 1000, f"download ({len(dl)} bytes)")
    if album.cover_art:
        r = await c.get_cover_art(album.cover_art, size=128)
        img = await r.read()
        check(r.status == 200 and img[:2] == b"\xff\xd8", f"getCoverArt size=128 ({len(img)} bytes)")

    # 6. Star / unstar, scrobble.
    check(await c.star(sids=[song.id], album_ids=[album.id]), "star")
    st = await c.get_starred2()
    check(any(s.id == song.id for s in (st.song or [])) and any(x.id == album.id for x in (st.album or [])), "getStarred2")
    check(await c.unstar(sids=[song.id]), "unstar")
    check(not any(s.id == song.id for s in ((await c.get_starred2()).song or [])), "unstarred")
    before = (await c.get_song(song.id)).play_count or 0
    check(await c.scrobble(song.id, submission=True), "scrobble")
    check((await c.get_song(song.id)).play_count == before + 1, "playCount incremented")

    # 7. Playlists.
    ids = [s.id for s in album.song][:3] or [song.id]
    check(await c.create_playlist(name="Smoke Test", song_ids=ids), "createPlaylist")
    pl = next(p for p in await c.get_playlists() if p.name == "Smoke Test")
    check(pl.song_count == len(ids), f"getPlaylists ({pl.id}, {pl.song_count} songs)")
    check(await c.update_playlist(pl.id, name="Smoke Test 2", song_ids_to_add=[song.id], song_indices_to_remove=[0]), "updatePlaylist")
    got = await c.get_playlist(pl.id)
    check(got.name == "Smoke Test 2" and [e.id for e in got.entry] == ids[1:] + [song.id], "getPlaylist after update")
    check(await c.delete_playlist(pl.id), "deletePlaylist")

    # 8. Misc.
    check((await c.get_user(a.user)).username.lower() == a.user.lower(), "getUser")
    lyr = await c.get_lyrics_by_song_id(song.id)
    check(isinstance(lyr, list), f"getLyricsBySongId ({sum(len(x.line or []) for x in lyr)} lines)")
    check((await c.get_scan_status()).count > 0, "getScanStatus (admin)")
    await c.cleanup()

    # 9. apiKey auth.
    k = connect(base, port, api_key=app_pw)
    check(await k.ping(), "ping (apiKey)")
    await k.cleanup()

    # 10. Default XML output is well-formed.
    q = urllib.parse.urlencode({"u": a.user, "p": a.password, "v": "1.16.1", "c": "smoke", "id": album.id})
    with urllib.request.urlopen(f"{a.url}/rest/getAlbum.view?{q}", timeout=30) as r:
        root = ET.fromstring(r.read())
    ns = "{http://subsonic.org/restapi}"
    check(root.tag == f"{ns}subsonic-response" and root.get("status") == "ok"
          and len(root.findall(f"{ns}album/{ns}song")) == len(album.song), "XML getAlbum")

    print(f"\nall {CHECKS} checks passed")


if __name__ == "__main__":
    asyncio.run(main())
