//! Mesic server binary.
use mesic_server::{app, auth, config, db, scanner, state::AppState, transcode};
use std::net::SocketAddr;

fn main() -> anyhow::Result<()> {
    match std::env::args().nth(1).as_deref() {
        Some("analyze-audio") => {
            mesic_server::recommend::analyze_cli(&std::env::args().skip(2).collect::<Vec<_>>())
        }
        Some("loudness") => {
            mesic_server::scanner::loudness_cli(&std::env::args().skip(2).collect::<Vec<_>>())
        }
        Some("spectrum-audio") => {
            mesic_server::spectrum::spectrum_cli(&std::env::args().skip(2).collect::<Vec<_>>())
        }
        _ => {}
    }
    use tracing_subscriber::prelude::*;
    tracing_subscriber::registry()
        .with(
            tracing_subscriber::EnvFilter::try_from_default_env()
                .unwrap_or_else(|_| "info,sqlx=warn,symphonia=warn".into()),
        )
        .with(tracing_subscriber::fmt::layer())
        // Last ~500 lines kept in memory for the admin logs page.
        .with(mesic_server::admin::log_layer())
        .init();
    let rt = tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .max_blocking_threads(16)
        .enable_all()
        .build()?;
    let args: Vec<String> = std::env::args().collect();
    match args.get(1).map(String::as_str) {
        Some("healthcheck") => std::process::exit(if rt.block_on(healthcheck()) { 0 } else { 1 }),
        Some("backup") => rt.block_on(backup(args.get(2).cloned())),
        _ => rt.block_on(run()),
    }
}

/// Used by the Docker HEALTHCHECK (distroless has no curl).
async fn healthcheck() -> bool {
    let port = std::env::var("PORT").unwrap_or_else(|_| "8080".into());
    let req = reqwest::Client::new()
        .get(format!("http://127.0.0.1:{port}/health"))
        .timeout(std::time::Duration::from_secs(3))
        .send();
    matches!(req.await, Ok(r) if r.status().is_success())
}

/// Safe online snapshot of the database with `VACUUM INTO`.
async fn backup(path: Option<String>) -> anyhow::Result<()> {
    let config = config::Config::from_env()?;
    let out = match path {
        Some(p) => std::path::PathBuf::from(p),
        None => config
            .data_dir
            .join("backups")
            .join(format!("mesic-{}.db", db::now())),
    };
    if let Some(dir) = out.parent() {
        std::fs::create_dir_all(dir)?;
    }
    anyhow::ensure!(!out.exists(), "{} already exists", out.display());
    let pool = db::open(&config.data_dir.join("mesic.db")).await?;
    sqlx::query("VACUUM INTO ?")
        .bind(out.to_string_lossy().to_string())
        .execute(&pool)
        .await?;
    println!("{}", out.display());
    Ok(())
}

async fn run() -> anyhow::Result<()> {
    let config = config::Config::from_env()?;
    let db = db::open(&config.data_dir.join("mesic.db")).await?;
    let port = config.port;
    mesic_server::admin::clean_upload_tmp(&config.data_dir);
    let state = AppState::new(db, config);
    // Keys used to come from env vars; copy them into Settings, Integrations once.
    mesic_server::integrations::import_env(&state.db, |k| std::env::var(k).ok()).await?;
    auth::bootstrap_admin(&state).await?;
    scanner::restore_last_finished(&state).await;
    scanner::trigger_scan(&state).await;
    let _watcher = scanner::start_watcher(&state);
    transcode::spawn_workers(&state);
    mesic_server::recommend::spawn(&state);
    mesic_server::social::spawn(&state);
    mesic_server::update::spawn(&state);

    let listener = tokio::net::TcpListener::bind(SocketAddr::from(([0, 0, 0, 0], port))).await?;
    tracing::info!("listening on :{port}");
    axum::serve(
        listener,
        app(state).into_make_service_with_connect_info::<SocketAddr>(),
    )
    .with_graceful_shutdown(async {
        let mut term = tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate())
            .expect("signal");
        tokio::select! { _ = tokio::signal::ctrl_c() => {}, _ = term.recv() => {} }
    })
    .await?;
    Ok(())
}
