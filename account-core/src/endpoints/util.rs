//! Query construction and JSON helpers for account endpoints.

use serde_json::Value;

pub fn go_query_escape(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for b in s.bytes() {
        match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => {
                out.push(b as char)
            }
            b' ' => out.push('+'),
            _ => out.push_str(&format!("%{b:02X}")),
        }
    }
    out
}

fn restore_placeholders(query: &str) -> String {
    query
        .replace("%7Bdevice_id%7D", "{device_id}")
        .replace("%7Binstall_id%7D", "{install_id}")
        .replace("%7Bsecret_key%7D", "{secret_key}")
}

pub fn encode_query(items: &[(String, String)]) -> String {
    let mut values = items.to_vec();
    values.sort_by(|a, b| a.0.cmp(&b.0));
    let joined = values
        .iter()
        .map(|(key, value)| format!("{}={}", go_query_escape(key), go_query_escape(value)))
        .collect::<Vec<_>>()
        .join("&");
    restore_placeholders(&joined)
}

pub fn build_upstream_url(host: &str, path: &str, params: &[(String, String)]) -> String {
    let base = format!(
        "{}/{}",
        host.trim_end_matches('/'),
        path.trim_start_matches('/')
    );
    if params.is_empty() {
        base
    } else {
        format!("{base}?{}", encode_query(params))
    }
}

pub fn int_default(raw: &str, default: i64) -> i64 {
    if raw.is_empty() {
        default
    } else {
        raw.parse::<i64>().unwrap_or(default)
    }
}

pub fn raw_json(raw: &[u8]) -> Result<Value, crate::error::ApiError> {
    serde_json::from_slice(raw)
        .map_err(|error| crate::error::ApiError::Internal(format!("parse upstream json: {error}")))
}

pub fn user_agent_headers(agent: &str) -> Vec<(String, String)> {
    vec![("User-Agent".to_string(), agent.to_string())]
}
