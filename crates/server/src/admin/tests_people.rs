//! Admin people pages: users (suspend, sign out, user page sections), playlists, share links.
use super::tests::{add_track, call, get, post_form, setup, users};
use axum::http::{header, StatusCode};

fn location(h: &axum::http::HeaderMap) -> String {
    h[header::LOCATION].to_str().unwrap().to_string()
}

#[test]
fn relative_times() {
    use super::users::{ago, until};
    let now = 1_767_225_600; // 2026-01-01 00:00 UTC
    assert_eq!(ago(None, now), "never");
    assert_eq!(ago(Some(now - 10), now), "just now");
    assert_eq!(ago(Some(now - 300), now), "5 min ago");
    assert_eq!(ago(Some(now - 3 * 3600), now), "3 h ago");
    assert_eq!(ago(Some(now - 86400 - 5), now), "yesterday");
    assert_eq!(ago(Some(now - 4 * 86400), now), "4 days ago");
    assert_eq!(ago(Some(now - 21 * 86400), now), "3 weeks ago");
    assert_eq!(ago(Some(now - 400 * 86400), now), "2024-11-27");
    assert_eq!(until(Some(now + 90), now), "in 1 min");
    assert_eq!(until(Some(now + 5 * 86400), now), "in 5 days");
    assert_eq!(until(Some(now - 120), now), "2 min ago");
    assert_eq!(super::users::initial("élodie"), "É");
    assert!(super::users::hue("bob") < 6);
}

#[tokio::test(flavor = "multi_thread")]
async fn suspend_restore_and_sign_out() {
    let (_d, st) = setup().await;
    let (admin, _bob, bob_id) = users(&st).await;
    let bob_sessions = |st: crate::state::AppState| async move {
        sqlx::query_scalar::<_, i64>("SELECT COUNT(*) FROM sessions WHERE user_id = ?")
            .bind(bob_id)
            .fetch_one(&st.db)
            .await
            .unwrap()
    };
    assert_eq!(bob_sessions(st.clone()).await, 1);

    // Suspend from the user page: back to its access section, signed out, can't log in.
    let uri = format!("/admin/users/{bob_id}/status");
    let (s, h, _) = call(&st, post_form(&uri, Some(&admin), "enabled=0&back=user")).await;
    assert!(s.is_redirection());
    let loc = location(&h);
    assert!(
        loc.starts_with(&format!("/admin/users/{bob_id}?tab=access&msg=")),
        "{loc}"
    );
    let disabled: bool = sqlx::query_scalar("SELECT disabled FROM users WHERE id = ?")
        .bind(bob_id)
        .fetch_one(&st.db)
        .await
        .unwrap();
    assert!(disabled);
    assert_eq!(bob_sessions(st.clone()).await, 0);
    assert!(crate::auth::check_login(&st, "127.0.0.1", "bob", "secret2")
        .await
        .is_err());
    let (_, _, page) = call(&st, get(&loc, Some(&admin))).await;
    assert!(page.contains("Suspended bob") && page.contains("This account is suspended"));
    // The access section opens first.
    assert!(
        page.contains(r#"class="ppl-tabpanel on" id="access""#),
        "{page}"
    );
    let (_, _, list) = call(&st, get("/admin/users", Some(&admin))).await;
    assert!(list.contains("suspended") && list.contains("Restore account"));

    // Restore from the list: back to the list.
    let (_, h, _) = call(&st, post_form(&uri, Some(&admin), "enabled=1")).await;
    assert!(location(&h).starts_with("/admin/users?msg="));
    assert!(crate::auth::check_login(&st, "127.0.0.1", "bob", "secret2")
        .await
        .is_ok());

    // You can't suspend yourself.
    let (_, h, _) = call(
        &st,
        post_form("/admin/users/1/status", Some(&admin), "enabled=0"),
    )
    .await;
    assert!(location(&h).contains("msg=%21"));
    let me: bool = sqlx::query_scalar("SELECT disabled FROM users WHERE id = 1")
        .fetch_one(&st.db)
        .await
        .unwrap();
    assert!(!me);

    // Sign out everywhere: sessions gone, access tokens invalidated.
    super::tests::session(&st, bob_id).await;
    let gen0: i64 = sqlx::query_scalar("SELECT token_gen FROM users WHERE id = ?")
        .bind(bob_id)
        .fetch_one(&st.db)
        .await
        .unwrap();
    let (s, h, _) = call(
        &st,
        post_form(&format!("/admin/users/{bob_id}/signout"), Some(&admin), ""),
    )
    .await;
    assert!(s.is_redirection() && location(&h).contains("tab=access"));
    assert_eq!(bob_sessions(st.clone()).await, 0);
    let gen1: i64 = sqlx::query_scalar("SELECT token_gen FROM users WHERE id = ?")
        .bind(bob_id)
        .fetch_one(&st.db)
        .await
        .unwrap();
    assert!(gen1 > gen0);

    // Downloads toggled from the user page return there; from the list, to the list.
    let (_, h, _) = call(
        &st,
        post_form(
            &format!("/admin/users/{bob_id}/downloads"),
            Some(&admin),
            "enabled=0&back=user",
        ),
    )
    .await;
    assert!(location(&h).starts_with(&format!("/admin/users/{bob_id}?tab=access")));
    let (_, h, _) = call(
        &st,
        post_form(
            &format!("/admin/users/{bob_id}/downloads"),
            Some(&admin),
            "enabled=1",
        ),
    )
    .await;
    assert!(location(&h).starts_with("/admin/users?"));

    // Device page section and unknown tabs fall back to the listening overview.
    let (s, _, page) = call(
        &st,
        get(&format!("/admin/users/{bob_id}?tab=devices"), Some(&admin)),
    )
    .await;
    assert_eq!(s, StatusCode::OK);
    assert!(page.contains(r#"class="ppl-tabpanel on" id="devices""#));
    let (_, _, page) = call(
        &st,
        get(&format!("/admin/users/{bob_id}?tab=nope"), Some(&admin)),
    )
    .await;
    assert!(page.contains(r#"class="ppl-tabpanel on" id="overview""#));

    // Non-admins can't use the new actions.
    let bob2 = super::tests::session(&st, bob_id).await;
    for uri in [
        format!("/admin/users/{bob_id}/status"),
        format!("/admin/users/{bob_id}/signout"),
        "/admin/shares/revoke-expired".to_string(),
    ] {
        let (s, _, _) = call(&st, post_form(&uri, Some(&bob2), "enabled=0")).await;
        assert_eq!(s, StatusCode::FORBIDDEN, "{uri}");
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn user_page_listening_summary() {
    let (_d, st) = setup().await;
    let (admin, _, bob_id) = users(&st).await;
    add_track(&st, 1, "Morning Tune").await;
    let now = crate::db::now();
    for (i, at) in [now - 1, now - 2, now - 3 * 86400].iter().enumerate() {
        sqlx::query(
            "INSERT INTO plays(user_id, track_id, played_at, listened_ms, skipped) VALUES (?, 1, ?, 120000, ?)",
        )
        .bind(bob_id)
        .bind(at)
        .bind(i == 2)
        .execute(&st.db)
        .await
        .unwrap();
    }
    sqlx::query("INSERT INTO playlists(owner_id, name, created_at, updated_at) VALUES (?, 'Road trip', 0, 0)")
        .bind(bob_id)
        .execute(&st.db)
        .await
        .unwrap();
    let (_, _, page) = call(&st, get(&format!("/admin/users/{bob_id}"), Some(&admin))).await;
    for want in [
        "3 in the last 30 days",
        "33%",
        "6 min in total",
        "Morning Tune — Artist",
        "Road trip",
        "the busiest day had 2",
        "<rect class=\"on\"",
        "/admin/playlists?q=bob",
    ] {
        assert!(page.contains(want), "missing {want}: {page}");
    }
    // The list shows activity and counts.
    let (_, _, list) = call(&st, get("/admin/users", Some(&admin))).await;
    assert!(
        list.contains("just now") && list.contains("1 playlist"),
        "{list}"
    );
    // Playlists page: owner link, track count, prefilled search.
    sqlx::query("INSERT INTO playlist_tracks(playlist_id, position, track_id, added_at) VALUES (1, 0, 1, 0)")
        .execute(&st.db)
        .await
        .unwrap();
    let (_, _, pl) = call(&st, get("/admin/playlists?q=bob", Some(&admin))).await;
    assert!(
        pl.contains("Road trip")
            && pl.contains(&format!("/admin/users/{bob_id}"))
            && pl.contains("value=\"bob\"")
            && pl.contains("3 min"),
        "{pl}"
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn shares_page_and_expired_cleanup() {
    let (_d, st) = setup().await;
    let (admin, _, bob_id) = users(&st).await;
    let (_, _, empty) = call(&st, get("/admin/shares", Some(&admin))).await;
    assert!(empty.contains("No share links") && !empty.contains("Remove expired"));
    add_track(&st, 1, "Morning Tune").await;
    let now = crate::db::now();
    for (token, exp) in [
        ("tok-old-aaaaaaaa", Some(now - 86400)),
        ("tok-soon-bbbbbbb", Some(now + 2 * 3600 + 30)),
        ("tok-ever-ccccccc", None),
    ] {
        sqlx::query("INSERT INTO share_links(token, user_id, kind, target_id, created_at, expires_at, views) VALUES (?, ?, 'track', 1, ?, ?, 2)")
            .bind(token)
            .bind(bob_id)
            .bind(now - 7200)
            .bind(exp)
            .execute(&st.db)
            .await
            .unwrap();
    }
    let (_, _, page) = call(&st, get("/admin/shares", Some(&admin))).await;
    for want in [
        "Remove expired (1)",
        "never expires",
        "expires in 2 h",
        "expired yesterday",
        "/admin/library/track/1",
        "/s/tok-soon-bbbbbbb",
        "Morning Tune",
        ">6<",
    ] {
        assert!(page.contains(want), "missing {want}: {page}");
    }
    let (s, h, _) = call(
        &st,
        post_form("/admin/shares/revoke-expired", Some(&admin), ""),
    )
    .await;
    assert!(s.is_redirection());
    let (_, _, page) = call(&st, get(&location(&h), Some(&admin))).await;
    assert!(page.contains("Removed 1 expired share link."), "{page}");
    let left: Vec<String> = sqlx::query_scalar("SELECT token FROM share_links ORDER BY token")
        .fetch_all(&st.db)
        .await
        .unwrap();
    assert_eq!(left, ["tok-ever-ccccccc", "tok-soon-bbbbbbb"]);
    let (_, h, _) = call(
        &st,
        post_form("/admin/shares/revoke-expired", Some(&admin), ""),
    )
    .await;
    assert!(location(&h).contains("No%20expired"));
}
