use fq_account_core::device::pool_crypto::{
    decrypt_pool_file, encrypt_pool_file, pool_file_is_encrypted, provision_pool_key,
};

const KEY: [u8; 32] = [0x42; 32];
// The provisioned key is process-global; serialize tests that replace it.
static KEY_LOCK: std::sync::Mutex<()> = std::sync::Mutex::new(());

fn key_lock() -> std::sync::MutexGuard<'static, ()> {
    KEY_LOCK.lock().unwrap_or_else(|error| error.into_inner())
}

// AES-256-CBC + HMAC-SHA256 fixture generated from the frozen scheme:
// FQPOOL1 || iv[16] || hmac[32] || AES-CBC(PKCS7(pool JSON)),
// enc=SHA256("fqapp-pool-enc"||key), mac=SHA256("fqapp-pool-mac"||key).
const ENCRYPTED_POOL_BASE64: &str = "RlFQT09MMSQkJCQkJCQkJCQkJCQkJCTa42JjIvBOwZ30Hv4fLRMQBMd3jrLfx4uKDYqBRrAFk7CuFwSKGD49miB/NBflkIIJtBvmoWl6PYLoDHG9yRuVPS0rpC3OhuSVgtSK5XoGXNIL+CW3wo8auAMtrwZFtnZyI8syfJ7mYvkIjlyBESvHqdlRPhp1WTr/NLu0RDR/Xr4EqXw2Lng5YBTez8MEh46UAtNO0oZtAX3B/qauMlnV/y9cVq1qlgh0kgwqkipDM/YfNfdq+0cNL8aXJ8iRmSRRPZXT8V/9BhVaJZurc+yG0y2nQs4JiRvbyyCZ7KcTCH6/CPWd7h00XYysW43ugwNt7ClL88FpmbTE0aAXHRmDGXgXE/cpbRGoRYvYsdK/ANcskdoB8wlm1mE+dVcffFgYLj2A3tQ9kv7VlaUBgEGaCPgbOHTKm/ddyGB3NNu0Eg==";

#[test]
fn decrypts_a_pool_created_by_the_existing_key_scheme() {
    let _guard = key_lock();
    provision_pool_key(KEY.to_vec()).unwrap();
    let encrypted = base64::Engine::decode(
        &base64::engine::general_purpose::STANDARD,
        ENCRYPTED_POOL_BASE64,
    )
    .unwrap();
    assert!(pool_file_is_encrypted(&encrypted));
    let plain = decrypt_pool_file(&encrypted).expect("existing pool fixture must decrypt");
    let pool: serde_json::Value = serde_json::from_slice(&plain).unwrap();
    assert_eq!(pool["android"][0]["device_id"], "1001");
    assert_eq!(pool["android"][0]["install_id"], "2002");
    assert_eq!(pool["android"][0]["cdid"], "cdid-fixture");
}

#[test]
fn encrypted_pool_round_trip_rejects_tampering_and_wrong_key() {
    let _guard = key_lock();
    provision_pool_key(KEY.to_vec()).unwrap();
    let plain = br#"{"android":[],"last_update":"2026-01-01 00:00:00"}"#;
    let encrypted = encrypt_pool_file(plain).unwrap();
    assert!(pool_file_is_encrypted(&encrypted));
    assert_eq!(decrypt_pool_file(&encrypted).unwrap(), plain);

    let mut tampered = encrypted.clone();
    let last = tampered.len() - 1;
    tampered[last] ^= 1;
    assert!(decrypt_pool_file(&tampered).is_err());

    provision_pool_key([0x24; 32].to_vec()).unwrap();
    assert!(decrypt_pool_file(&encrypted).is_err());
}
