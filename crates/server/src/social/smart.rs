//! Smart playlists: JSON rules compiled to parameterized SQL.
//!
//! ```json
//! { "match": "all", "limit": 100, "sort": "play_count", "order": "desc",
//!   "rules": [ { "field": "genre", "op": "contains", "value": "rock" },
//!              { "field": "year", "op": "between", "value": [1990, 1999] },
//!              { "field": "last_played", "op": "not_in_last_days", "value": 30 } ] }
//! ```
//! Fields, operators and sort keys are closed enums mapped to fixed SQL fragments; every value is a
//! bound parameter. The SQL is never built from user strings.
use crate::api::{track_row, TRACK_SELECT};
use crate::error::{AppError, AppResult};
use crate::state::AppState;
use mesic_core::{Id, Track};
use serde::Deserialize;
use serde_json::Value;

pub const MAX_RULES: usize = 20;
pub const DEFAULT_LIMIT: i64 = 500;
pub const MAX_LIMIT: i64 = 5000;

#[derive(Debug, Clone, Copy, Default, Deserialize, PartialEq)]
#[serde(rename_all = "lowercase")]
pub enum Match {
    #[default]
    All,
    Any,
}

#[derive(Debug, Clone, Copy, Deserialize, PartialEq)]
#[serde(rename_all = "snake_case")]
pub enum Field {
    Genre,
    Artist,
    Album,
    Title,
    Year,
    PlayCount,
    Rating,
    AddedAt,
    LastPlayed,
    Liked,
}

#[derive(Debug, Clone, Copy, Deserialize, PartialEq)]
#[serde(rename_all = "snake_case")]
pub enum Op {
    Eq,
    Ne,
    Contains,
    Gt,
    Lt,
    Between,
    InLastDays,
    NotInLastDays,
}

#[derive(Debug, Clone, Copy, Deserialize, PartialEq)]
#[serde(rename_all = "snake_case")]
pub enum SortKey {
    Title,
    Artist,
    Album,
    Year,
    AddedAt,
    PlayCount,
    LastPlayed,
    Rating,
    Random,
}

#[derive(Debug, Clone, Copy, Default, Deserialize, PartialEq)]
#[serde(rename_all = "lowercase")]
pub enum Order {
    #[default]
    Asc,
    Desc,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Rule {
    pub field: Field,
    pub op: Op,
    pub value: Value,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Rules {
    #[serde(default, rename = "match")]
    pub match_: Match,
    #[serde(default)]
    pub rules: Vec<Rule>,
    #[serde(default)]
    pub limit: Option<i64>,
    #[serde(default)]
    pub sort: Option<SortKey>,
    #[serde(default)]
    pub order: Option<Order>,
}

/// A bound SQL value.
#[derive(Debug, Clone, PartialEq)]
pub enum Param {
    Int(i64),
    Text(String),
}

/// Compiled query: `?1` = viewer (for `liked` in the row), `?2` = owner (whose plays/ratings the rules use),
/// then `params` from `?3` on; the last param is the limit.
#[derive(Debug, Clone)]
pub struct Compiled {
    pub sql: String,
    /// The WHERE condition alone (placeholders as in `sql`, without the limit).
    pub filter: String,
    pub params: Vec<Param>,
}

#[derive(Clone, Copy, PartialEq)]
enum Kind {
    Text,
    Num,
    Date,
    Bool,
}

fn field_sql(f: Field) -> (&'static str, Kind) {
    match f {
        Field::Genre => ("t.genre", Kind::Text),
        Field::Artist => ("ar.name", Kind::Text),
        Field::Album => ("al.title", Kind::Text),
        Field::Title => ("t.title", Kind::Text),
        Field::Year => ("t.year", Kind::Num),
        Field::PlayCount => ("(SELECT COUNT(*) FROM plays sp WHERE sp.user_id = ?2 AND sp.track_id = t.id AND sp.skipped = 0)", Kind::Num),
        Field::Rating => ("COALESCE((SELECT sr.rating FROM track_ratings sr WHERE sr.user_id = ?2 AND sr.track_id = t.id), \
            (SELECT sl.rating FROM likes sl WHERE sl.user_id = ?2 AND sl.track_id = t.id), 0)", Kind::Num),
        Field::AddedAt => ("t.added_at", Kind::Date),
        Field::LastPlayed => ("(SELECT MAX(sp.played_at) FROM plays sp WHERE sp.user_id = ?2 AND sp.track_id = t.id)", Kind::Date),
        Field::Liked => ("EXISTS(SELECT 1 FROM likes sl WHERE sl.user_id = ?2 AND sl.track_id = t.id)", Kind::Bool),
    }
}

fn sort_sql(k: SortKey) -> &'static str {
    match k {
        SortKey::Title => "t.title COLLATE NOCASE",
        SortKey::Artist => "ar.name COLLATE NOCASE",
        SortKey::Album => "al.title COLLATE NOCASE",
        SortKey::Year => "t.year",
        SortKey::AddedAt => "t.added_at",
        SortKey::PlayCount => field_sql(Field::PlayCount).0,
        SortKey::LastPlayed => field_sql(Field::LastPlayed).0,
        SortKey::Rating => field_sql(Field::Rating).0,
        SortKey::Random => "RANDOM()",
    }
}

fn like_escape(s: &str) -> String {
    s.replace('\\', "\\\\")
        .replace('%', "\\%")
        .replace('_', "\\_")
}

const MAX_NUM: i64 = 1_000_000_000_000;

fn int(v: &Value, what: &str) -> Result<i64, String> {
    v.as_i64()
        .filter(|n| n.abs() <= MAX_NUM)
        .ok_or_else(|| format!("{what}: expected an integer"))
}

fn text(v: &Value, what: &str) -> Result<String, String> {
    let s = v
        .as_str()
        .ok_or_else(|| format!("{what}: expected a string"))?;
    if s.is_empty() || s.chars().count() > 200 {
        return Err(format!("{what}: 1-200 characters"));
    }
    Ok(s.to_string())
}

fn pair(v: &Value, what: &str) -> Result<(i64, i64), String> {
    match v.as_array().map(Vec::as_slice) {
        Some([a, b]) => {
            let (a, b) = (int(a, what)?, int(b, what)?);
            if a > b {
                return Err(format!("{what}: between needs [low, high]"));
            }
            Ok((a, b))
        }
        _ => Err(format!("{what}: between needs [low, high]")),
    }
}

fn days(v: &Value, what: &str) -> Result<i64, String> {
    let d = int(v, what)?;
    if !(1..=36_500).contains(&d) {
        return Err(format!("{what}: days must be 1-36500"));
    }
    Ok(d)
}

/// Parses and validates rules JSON (unknown fields, operators or sort keys are errors).
pub fn parse(v: &Value) -> Result<Rules, String> {
    let r: Rules = serde_json::from_value(v.clone()).map_err(|e| format!("smart rules: {e}"))?;
    if r.rules.len() > MAX_RULES {
        return Err(format!("smart rules: at most {MAX_RULES} rules"));
    }
    if let Some(l) = r.limit {
        if !(1..=MAX_LIMIT).contains(&l) {
            return Err(format!("smart rules: limit must be 1-{MAX_LIMIT}"));
        }
    }
    compile(&r, 0)?;
    Ok(r)
}

/// 400 unless `v` is a valid rules object.
pub fn validate(v: &Value) -> AppResult<()> {
    parse(v).map(|_| ()).map_err(AppError::BadRequest)
}

/// Pushes a param and returns its placeholder: ?3, ?4, ...
fn next(params: &mut Vec<Param>, p: Param) -> String {
    params.push(p);
    format!("?{}", params.len() + 2)
}

fn check_num(f: Field, v: &Value, what: &str) -> Result<(), String> {
    if f == Field::Rating {
        let n = int(v, what)?;
        if !(0..=5).contains(&n) {
            return Err(format!("{what}: rating must be 0-5"));
        }
    }
    Ok(())
}

/// Compiles rules into a full track query. `now` = unix seconds (for day-relative operators).
pub fn compile(r: &Rules, now: i64) -> Result<Compiled, String> {
    let mut params: Vec<Param> = Vec::new();
    let mut conds: Vec<String> = Vec::new();
    for (i, rule) in r.rules.iter().enumerate() {
        let what = format!("rule {}", i + 1);
        let (e, kind) = field_sql(rule.field);
        let v = &rule.value;
        let p = &mut params;
        let c = match (kind, rule.op) {
            (Kind::Text, Op::Eq) => {
                format!(
                    "{e} = {} COLLATE NOCASE",
                    next(p, Param::Text(text(v, &what)?))
                )
            }
            (Kind::Text, Op::Ne) => format!(
                "({e} IS NULL OR {e} <> {} COLLATE NOCASE)",
                next(p, Param::Text(text(v, &what)?))
            ),
            (Kind::Text, Op::Contains) => {
                let pat = format!("%{}%", like_escape(&text(v, &what)?));
                format!("{e} LIKE {} ESCAPE '\\'", next(p, Param::Text(pat)))
            }
            (Kind::Num | Kind::Date, Op::Eq) => {
                check_num(rule.field, v, &what)?;
                format!("{e} = {}", next(p, Param::Int(int(v, &what)?)))
            }
            (Kind::Num, Op::Ne) => {
                check_num(rule.field, v, &what)?;
                format!(
                    "({e} IS NULL OR {e} <> {})",
                    next(p, Param::Int(int(v, &what)?))
                )
            }
            (Kind::Num | Kind::Date, Op::Gt) => {
                format!("{e} > {}", next(p, Param::Int(int(v, &what)?)))
            }
            (Kind::Num | Kind::Date, Op::Lt) => {
                format!("{e} < {}", next(p, Param::Int(int(v, &what)?)))
            }
            (Kind::Num | Kind::Date, Op::Between) => {
                let (a, b) = pair(v, &what)?;
                let a = next(p, Param::Int(a));
                let b = next(p, Param::Int(b));
                format!("{e} BETWEEN {a} AND {b}")
            }
            (Kind::Date, Op::InLastDays) => {
                let since = now - days(v, &what)? * 86_400;
                format!("{e} >= {}", next(p, Param::Int(since)))
            }
            (Kind::Date, Op::NotInLastDays) => {
                let since = now - days(v, &what)? * 86_400;
                format!("({e} IS NULL OR {e} < {})", next(p, Param::Int(since)))
            }
            (Kind::Bool, Op::Eq | Op::Ne) => {
                let b = v
                    .as_bool()
                    .ok_or_else(|| format!("{what}: expected true or false"))?;
                let b = if rule.op == Op::Ne { !b } else { b };
                format!("{e} = {}", next(p, Param::Int(b as i64)))
            }
            _ => {
                return Err(format!(
                    "{what}: operator {:?} not allowed for field {:?}",
                    rule.op, rule.field
                ))
            }
        };
        conds.push(c);
    }
    let joiner = if r.match_ == Match::Any {
        " OR "
    } else {
        " AND "
    };
    let filter = if conds.is_empty() {
        "1".to_string()
    } else {
        format!("({})", conds.join(joiner))
    };
    let order = match r.sort {
        Some(SortKey::Random) => "RANDOM()".to_string(),
        Some(k) => {
            let dir = if r.order.unwrap_or_default() == Order::Desc {
                "DESC"
            } else {
                "ASC"
            };
            format!("{} {dir}, t.id", sort_sql(k))
        }
        None => {
            "ar.name COLLATE NOCASE, al.title COLLATE NOCASE, t.disc_no, t.track_no, t.id".into()
        }
    };
    let limit = r.limit.unwrap_or(DEFAULT_LIMIT).clamp(1, MAX_LIMIT);
    let lim = next(&mut params, Param::Int(limit));
    Ok(Compiled {
        sql: format!("{TRACK_SELECT} WHERE {filter} ORDER BY {order} LIMIT {lim}"),
        filter,
        params,
    })
}

/// Whether `track_id` satisfies the rules' conditions (sort and limit ignored), with `owner`'s stats.
pub async fn matches(st: &AppState, owner: Id, rules: &Value, track_id: Id) -> AppResult<bool> {
    let r = parse(rules).map_err(AppError::BadRequest)?;
    let mut c = compile(&r, crate::db::now()).map_err(AppError::BadRequest)?;
    // The limit is the last placeholder: reuse it for the track id.
    let n = c.params.len() + 2;
    *c.params.last_mut().expect("limit param") = Param::Int(track_id);
    let sql = format!("{TRACK_SELECT} WHERE {} AND t.id = ?{n}", c.filter);
    let mut q = sqlx::query(&sql).bind(0).bind(owner);
    for p in &c.params {
        q = match p {
            Param::Int(i) => q.bind(*i),
            Param::Text(s) => q.bind(s.clone()),
        };
    }
    Ok(q.fetch_optional(&st.db).await?.is_some())
}

/// Runs a playlist's rules: stats come from `owner`, the `liked` flag from `viewer`.
pub async fn evaluate(
    st: &AppState,
    viewer: Id,
    owner: Id,
    rules: &Value,
) -> AppResult<Vec<Track>> {
    let r = parse(rules).map_err(AppError::BadRequest)?;
    let c = compile(&r, crate::db::now()).map_err(AppError::BadRequest)?;
    let mut q = sqlx::query(&c.sql).bind(viewer).bind(owner);
    for p in &c.params {
        q = match p {
            Param::Int(i) => q.bind(*i),
            Param::Text(s) => q.bind(s.clone()),
        };
    }
    Ok(q.fetch_all(&st.db).await?.iter().map(track_row).collect())
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn c(v: Value) -> Result<Compiled, String> {
        parse(&v).and_then(|r| compile(&r, 1_000_000))
    }

    #[test]
    fn compiles_to_placeholders() {
        let q = c(
            json!({"match": "any", "sort": "play_count", "order": "desc", "limit": 10, "rules": [
                {"field": "genre", "op": "contains", "value": "ro%ck"},
                {"field": "year", "op": "between", "value": [1990, 1999]},
                {"field": "last_played", "op": "not_in_last_days", "value": 2},
                {"field": "rating", "op": "gt", "value": 3},
                {"field": "liked", "op": "eq", "value": true},
            ]}),
        )
        .unwrap();
        assert_eq!(
            q.params,
            vec![
                Param::Text("%ro\\%ck%".into()),
                Param::Int(1990),
                Param::Int(1999),
                Param::Int(1_000_000 - 2 * 86_400),
                Param::Int(3),
                Param::Int(1),
                Param::Int(10),
            ]
        );
        assert!(q.sql.contains("t.genre LIKE ?3 ESCAPE"));
        assert!(q.sql.contains("t.year BETWEEN ?4 AND ?5"));
        assert!(q.sql.contains(" OR "));
        assert!(q.sql.ends_with("LIMIT ?9"));
        assert!(q.sql.contains("DESC, t.id"));
        // Empty rules: every track, default limit.
        let q = c(json!({})).unwrap();
        assert!(q.sql.contains("WHERE 1 ORDER BY"));
        assert_eq!(q.params, vec![Param::Int(DEFAULT_LIMIT)]);
    }

    #[test]
    fn rejects_bad_rules() {
        let too_many: Vec<Value> = (0..21)
            .map(|_| json!({"field": "year", "op": "eq", "value": 1}))
            .collect();
        for bad in [
            json!({"rules": [{"field": "genre; DROP TABLE tracks", "op": "eq", "value": "x"}]}),
            json!({"rules": [{"field": "genre", "op": "= 1 OR 1=1 --", "value": "x"}]}),
            json!({"rules": [{"field": "genre", "op": "gt", "value": "x"}]}),
            json!({"rules": [{"field": "year", "op": "contains", "value": 1}]}),
            json!({"rules": [{"field": "year", "op": "eq", "value": "1999 OR 1=1"}]}),
            json!({"rules": [{"field": "year", "op": "between", "value": [2000, 1990]}]}),
            json!({"rules": [{"field": "year", "op": "between", "value": [1990]}]}),
            json!({"rules": [{"field": "added_at", "op": "in_last_days", "value": 0}]}),
            json!({"rules": [{"field": "rating", "op": "eq", "value": 9}]}),
            json!({"rules": [{"field": "genre", "op": "eq", "value": ""}]}),
            json!({"rules": [{"field": "genre", "op": "eq", "value": "x", "extra": 1}]}),
            json!({"rules": [{"field": "liked", "op": "eq", "value": 1}]}),
            json!({"sort": "t.title; DROP TABLE users"}),
            json!({"order": "desc; --"}),
            json!({"match": "all) OR (1=1"}),
            json!({"limit": 0}),
            json!({"limit": 1_000_000}),
            json!({"limit": "10; DROP TABLE x"}),
            json!({"unknown": true}),
            json!("rules"),
            json!({ "rules": too_many }),
        ] {
            assert!(c(bad.clone()).is_err(), "accepted {bad}");
        }
    }

    #[test]
    fn injection_values_are_bound_not_inlined() {
        let evil = "x' OR 1=1; DROP TABLE tracks; --";
        let q = c(json!({"rules": [
            {"field": "artist", "op": "eq", "value": evil},
            {"field": "title", "op": "ne", "value": evil},
            {"field": "album", "op": "contains", "value": evil},
        ]}))
        .unwrap();
        assert!(!q.sql.contains("DROP"));
        assert!(!q.sql.contains("OR 1=1"));
        assert_eq!(q.params[0], Param::Text(evil.into()));
    }

    #[tokio::test]
    async fn injection_attempt_runs_harmlessly() {
        let dir = tempfile::tempdir().unwrap();
        let cfg = crate::config::Config::for_test(dir.path());
        std::fs::create_dir_all(&cfg.data_dir).unwrap();
        let db = crate::db::open(&cfg.data_dir.join("t.db")).await.unwrap();
        let st = AppState::new(db, cfg);
        sqlx::query("INSERT INTO artists(id, name, created_at) VALUES (1, 'A', 0)")
            .execute(&st.db)
            .await
            .unwrap();
        sqlx::query("INSERT INTO albums(id, artist_id, title, added_at) VALUES (1, 1, 'B', 0)")
            .execute(&st.db)
            .await
            .unwrap();
        sqlx::query("INSERT INTO tracks(id, path, mtime, size, title, artist_id, album_id, genre, added_at, updated_at) VALUES (1, '/x', 0, 0, 'T', 1, 1, 'Rock', 0, 0)")
            .execute(&st.db).await.unwrap();
        let rules = json!({"rules": [{"field": "genre", "op": "eq", "value": "x' OR '1'='1"}]});
        assert!(evaluate(&st, 0, 0, &rules).await.unwrap().is_empty());
        let rules = json!({"rules": [{"field": "genre", "op": "contains", "value": "%"}]});
        assert!(evaluate(&st, 0, 0, &rules).await.unwrap().is_empty());
        let rules = json!({"rules": [{"field": "genre", "op": "eq", "value": "rock"}]});
        assert_eq!(evaluate(&st, 0, 0, &rules).await.unwrap().len(), 1);
        let n: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM tracks")
            .fetch_one(&st.db)
            .await
            .unwrap();
        assert_eq!(n, 1);
    }
}
