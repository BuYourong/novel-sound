use std::ffi::{c_char, CStr, CString};
use std::path::PathBuf;

use serde_json::Value;

use fq_account_core::ffi::{fq_account_free_string, fq_account_start, fq_account_stop};

unsafe fn take_string(ptr: *mut c_char) -> Value {
    assert!(!ptr.is_null(), "ABI returned null");
    let text = CStr::from_ptr(ptr).to_string_lossy().into_owned();
    fq_account_free_string(ptr);
    serde_json::from_str(&text).unwrap_or_else(|error| panic!("invalid JSON {text}: {error}"))
}

fn fixture(tag: &str) -> (PathBuf, PathBuf, PathBuf, PathBuf) {
    let root = std::env::temp_dir().join(format!(
        "fq-account-abi-{tag}-{}-{}",
        std::process::id(),
        std::thread::current()
            .name()
            .unwrap_or("test")
            .replace(':', "-")
    ));
    let _ = std::fs::remove_dir_all(&root);
    std::fs::create_dir_all(root.join("config")).unwrap();
    let config = root.join("config/config.json");
    let pool = root.join("config/device_pool.json");
    let filter = root.join("config/filter.json");
    let runtime = root.join("runtime");
    std::fs::create_dir_all(&runtime).unwrap();
    std::fs::write(
        &config,
        r#"{"algorithm_type":"8404","network_proxy":{"enabled":false}}"#,
    )
    .unwrap();
    let device = serde_json::json!({
        "device_id": "1001",
        "install_id": "2002",
        "secret_key": "00112233445566778899aabbccddeeff",
        "platform": "android",
        "status": "active",
        "created_time": "2026-01-01 00:00:00",
        "last_used": "2026-01-01 00:00:00",
        "use_count": 0,
        "cdid": "cdid-abi"
    });
    std::fs::write(
        &pool,
        serde_json::to_vec(&serde_json::json!({
            "android": [device],
            "last_update": "2026-01-01 00:00:00"
        }))
        .unwrap(),
    )
    .unwrap();
    (config, pool, filter, runtime)
}

#[test]
fn start_stop_returns_random_loopback_credentials_and_rejects_bad_input() {
    unsafe {
        let invalid = CString::new("not-json").unwrap();
        let result = take_string(fq_account_start(invalid.as_ptr()));
        assert_eq!(result["ok"], false);

        let missing = CString::new("{}").unwrap();
        let result = take_string(fq_account_start(missing.as_ptr()));
        assert_eq!(result["ok"], false);

        let (config, pool, filter, runtime) = fixture("lifecycle");
        let input = CString::new(
            serde_json::json!({
                "config_path": config.to_string_lossy(),
                "pool_path": pool.to_string_lossy(),
                "filter_path": filter.to_string_lossy(),
                "runtime_dir": runtime.to_string_lossy(),
            })
            .to_string(),
        )
        .unwrap();
        let started = take_string(fq_account_start(input.as_ptr()));
        assert_eq!(started["ok"], true, "{started}");
        let port = started["port"].as_u64().expect("port") as u16;
        let token = started["token"].as_str().expect("token");
        assert!(port > 0);
        assert_eq!(token.len(), 64);

        let twice = take_string(fq_account_start(input.as_ptr()));
        assert_eq!(twice["ok"], false, "second start must be rejected");

        let origin = format!("http://127.0.0.1:{port}");
        let capabilities = format!("{origin}/api/v1/account/fanqie/capabilities");
        let response = reqwest::blocking::Client::new()
            .get(&capabilities)
            .bearer_auth(token)
            .send()
            .expect("blocking loopback request");
        assert_eq!(response.status(), 200);

        let stopped = take_string(fq_account_stop());
        assert_eq!(stopped["ok"], true);
        let stopped_again = take_string(fq_account_stop());
        assert_eq!(stopped_again["ok"], true, "stop is idempotent");

        // 主核心部署缺失时，账号组件仍可用内置网络/身份默认值启动；
        // filter_path 为空等同于没有启用任何响应过滤规则。
        let defaults_input = CString::new(
            serde_json::json!({
                "pool_path": pool.to_string_lossy(),
                "runtime_dir": runtime.to_string_lossy(),
            })
            .to_string(),
        )
        .unwrap();
        let defaults_started = take_string(fq_account_start(defaults_input.as_ptr()));
        assert_eq!(defaults_started["ok"], true, "{defaults_started}");
        let defaults_port = defaults_started["port"].as_u64().expect("port");
        let defaults_token = defaults_started["token"].as_str().expect("token");
        let defaults_response = reqwest::blocking::Client::new()
            .get(format!(
                "http://127.0.0.1:{defaults_port}/api/v1/account/fanqie/capabilities"
            ))
            .bearer_auth(defaults_token)
            .send()
            .expect("default-config loopback request");
        assert_eq!(defaults_response.status(), 200);
        assert_eq!(take_string(fq_account_stop())["ok"], true);

        let _ = std::fs::remove_dir_all(runtime.parent().unwrap());
    }
}
