//! C ABI: start/stop a private loopback account service.

use std::ffi::{c_char, CStr, CString};
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::sync::{Arc, Mutex, OnceLock};

use base64::Engine;
use serde_json::json;
use tokio::runtime::Runtime;

use crate::config::Config;
use crate::device::DevicePool;
use crate::endpoints::{Ctx, Server};
use crate::filter::FilterManager;
use crate::server::{serve_with_options, ListenMode, LoopbackHandle};
use crate::sign::Manager;
use crate::upstream::UpstreamClient;

struct AccountRuntime {
    runtime: Runtime,
    server: Arc<Server>,
    handle: LoopbackHandle,
}

static ACCOUNT_RUNTIME: OnceLock<Mutex<Option<AccountRuntime>>> = OnceLock::new();

fn runtime_slot() -> &'static Mutex<Option<AccountRuntime>> {
    ACCOUNT_RUNTIME.get_or_init(|| Mutex::new(None))
}

fn result_string(value: serde_json::Value) -> *mut c_char {
    let text = serde_json::to_string(&value)
        .unwrap_or_else(|_| "{\"ok\":false,\"error\":\"serialization failed\"}".to_string());
    match CString::new(text) {
        Ok(value) => value.into_raw(),
        Err(_) => CString::new("{\"ok\":false,\"error\":\"invalid response\"}")
            .expect("static response has no NUL")
            .into_raw(),
    }
}

fn error_string(error: impl AsRef<str>) -> *mut c_char {
    result_string(json!({"ok": false, "error": error.as_ref()}))
}

fn start_inner(input: &str) -> Result<serde_json::Value, String> {
    let args: serde_json::Value =
        serde_json::from_str(input).map_err(|_| "账号组件启动参数无效".to_string())?;
    let path = |key: &str| {
        args.get(key)
            .and_then(serde_json::Value::as_str)
            .unwrap_or("")
            .to_string()
    };
    let config_path = path("config_path");
    let pool_path = path("pool_path");
    let filter_path = path("filter_path");
    let runtime_dir = path("runtime_dir");
    let pool_key = path("pool_key");
    // config/filter 可省略并使用账号内置默认值；设备池和运行目录仍需明确。
    if pool_path.is_empty() || runtime_dir.is_empty() {
        return Err("账号组件缺少设备池或运行目录".to_string());
    }
    if !pool_key.is_empty() {
        let key = base64::engine::general_purpose::STANDARD
            .decode(pool_key)
            .map_err(|_| "账号设备池密钥无效".to_string())?;
        crate::device::pool_crypto::provision_pool_key(key)?;
    }

    let mut slot = runtime_slot()
        .lock()
        .map_err(|_| "账号组件状态锁不可用".to_string())?;
    if slot.is_some() {
        return Err("账号组件已经启动".to_string());
    }
    let runtime = tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .thread_name("fq-account-core")
        .enable_all()
        .build()
        .map_err(|error| format!("账号运行时创建失败: {error}"))?;

    let started = runtime.block_on(async {
        let cfg = Arc::new(Config::load(&config_path)?);
        crate::network::apply(&cfg.network_proxy)?;
        crate::device::register::set_upstream_identity(cfg.upstream.clone());
        let pool = DevicePool::for_runtime(&pool_path).await?;
        let up = Arc::new(UpstreamClient::new(pool.clone(), Manager::new())?);
        let filters = Arc::new(FilterManager::load_with_base(&filter_path, &runtime_dir)?);
        let ctx = Arc::new(Ctx {
            up,
            pool,
            cfg,
            filters,
        });
        let server = Arc::new(Server::for_account(ctx));
        let handle = serve_with_options(server.clone(), 0, ListenMode::Loopback, true).await?;
        Ok::<_, String>((server, handle))
    });

    let (server, handle) = match started {
        Ok(value) => value,
        Err(error) => return Err(error),
    };
    let port = handle.port;
    let token = handle.token.clone();
    *slot = Some(AccountRuntime {
        runtime,
        server,
        handle,
    });
    Ok(json!({"ok": true, "port": port, "token": token}))
}

fn stop_inner() -> Result<(), String> {
    let mut slot = runtime_slot()
        .lock()
        .map_err(|_| "账号组件状态锁不可用".to_string())?;
    let Some(account) = slot.take() else {
        return Ok(());
    };
    account.runtime.block_on(async {
        account.server.cancel_requests();
        account.handle.task.abort();
        account.server.ctx.pool.retire().await;
    });
    Ok(())
}

#[no_mangle]
pub unsafe extern "C" fn fq_account_start(input: *const c_char) -> *mut c_char {
    if input.is_null() {
        return error_string("启动参数为空");
    }
    let result = catch_unwind(AssertUnwindSafe(|| {
        let text = match CStr::from_ptr(input).to_str() {
            Ok(text) => text,
            Err(_) => return error_string("启动参数不是 UTF-8"),
        };
        match start_inner(text) {
            Ok(value) => result_string(value),
            Err(error) => error_string(error),
        }
    }));
    result.unwrap_or_else(|_| error_string("账号组件启动发生内部错误"))
}

#[no_mangle]
pub extern "C" fn fq_account_stop() -> *mut c_char {
    let result = catch_unwind(AssertUnwindSafe(stop_inner));
    match result {
        Ok(Ok(())) => result_string(json!({"ok": true})),
        Ok(Err(error)) => error_string(error),
        Err(_) => error_string("账号组件停止发生内部错误"),
    }
}

#[no_mangle]
pub unsafe extern "C" fn fq_account_free_string(value: *mut c_char) {
    if value.is_null() {
        return;
    }
    drop(CString::from_raw(value));
}
