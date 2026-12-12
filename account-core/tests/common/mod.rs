#![allow(dead_code)]

use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Arc;

use fq_account_core::config::Config;
use fq_account_core::device::DevicePool;
use fq_account_core::endpoints::{Ctx, Server};
use fq_account_core::filter::FilterManager;
use fq_account_core::sign::Manager;
use fq_account_core::upstream::UpstreamClient;

static COUNTER: AtomicU64 = AtomicU64::new(0);

pub struct TempDir {
    path: PathBuf,
}

impl TempDir {
    pub fn new(tag: &str) -> Self {
        let n = COUNTER.fetch_add(1, Ordering::SeqCst);
        let path = std::env::temp_dir().join(format!(
            "fq-account-core-test-{tag}-{}-{n}",
            std::process::id()
        ));
        let _ = std::fs::remove_dir_all(&path);
        std::fs::create_dir_all(&path).expect("create temp dir");
        Self { path }
    }

    pub fn path(&self) -> &Path {
        &self.path
    }

    pub fn join(&self, rel: &str) -> PathBuf {
        self.path.join(rel)
    }

    pub fn write(&self, rel: &str, contents: &str) -> PathBuf {
        let full = self.join(rel);
        if let Some(parent) = full.parent() {
            std::fs::create_dir_all(parent).expect("create parent");
        }
        std::fs::write(&full, contents).expect("write test file");
        full
    }
}

impl Drop for TempDir {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.path);
    }
}

pub const CONFIG_JSON: &str =
    r#"{"algorithm_type":"8404","port":0,"anti_crawler":{"enabled":false,"redirect_url":""}}"#;

pub async fn build_server(dir: &TempDir, pool_json: &str) -> Arc<Server> {
    let config_path = dir.write("config/config.json", CONFIG_JSON);
    let pool_path = dir.write("config/device_pool.json", pool_json);
    let filter_path = dir.join("config/filter.json");
    let cfg = Config::load(&config_path.to_string_lossy()).expect("config");
    let pool = DevicePool::new(&pool_path).await.expect("pool");
    let up = UpstreamClient::new(pool.clone(), Manager::new()).expect("upstream");
    let filters = Arc::new(
        FilterManager::load_with_base(
            &filter_path.to_string_lossy(),
            &dir.path().to_string_lossy(),
        )
        .expect("filters"),
    );
    Arc::new(Server::for_account(Arc::new(Ctx {
        up: Arc::new(up),
        pool,
        cfg: Arc::new(cfg),
        filters,
    })))
}

pub fn pool_json(count: usize) -> String {
    let devices: Vec<serde_json::Value> = (0..count)
        .map(|i| {
            serde_json::json!({
                "device_id": format!("{i:016}"),
                "install_id": format!("{}", 9_000_000_000_000_000_000u64 + i as u64),
                "secret_key": format!("{:032x}", i),
                "platform": "android",
                "status": "active",
                "created_time": "2026-01-01 00:00:00",
                "last_used": format!("2026-01-01 00:00:{i:02}"),
                "use_count": i,
                "cdid": format!("cdid-{i}")
            })
        })
        .collect();
    serde_json::json!({ "android": devices, "last_update": "2026-01-01 00:00:00" }).to_string()
}
