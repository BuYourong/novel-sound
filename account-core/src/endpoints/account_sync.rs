//! 番茄账号云进度与段评点赞的固定白名单写入。
//!
//! Cookie 只从 POST body 读取，不进入 URL、日志或设备轮换重试。

use serde_json::{json, Value};

use crate::dispatch::{Request, Response};
use crate::endpoints::Ctx;
use crate::sign::Manager;
use crate::upstream::http::account_transport;

const APP_ORIGIN: &str = "https://api5-normal-sinfonlineb.fqnovel.com";
const LIMIT: usize = 1024 * 1024;

fn response(status: u16, value: Value) -> Response {
    let mut response = Response::json(status, &value);
    response
        .headers
        .push(("cache-control".into(), "no-store".into()));
    response
}

fn failure(status: u16, message: &str) -> Response {
    response(
        status,
        json!({"code": 0, "success": false, "error": message}),
    )
}

pub fn valid_cookie(cookie: &str) -> bool {
    !cookie.is_empty()
        && cookie.len() <= 12 * 1024
        && cookie.bytes().all(|b| (0x20..=0x7e).contains(&b))
        && cookie.split(';').any(|part| {
            part.trim().split_once('=').is_some_and(|(key, value)| {
                matches!(key, "sessionid" | "sessionid_ss" | "sid_tt") && !value.is_empty()
            })
        })
}

fn required_id(value: Option<&Value>) -> Option<String> {
    let id = value?.as_str()?;
    if !id.is_empty() && id.len() <= 32 && id.bytes().all(|b| b.is_ascii_digit()) {
        Some(id.to_string())
    } else {
        None
    }
}

pub fn capabilities() -> Response {
    response(
        200,
        json!({
            "code": 0,
            "data": {
                // 保留旧字段值以兼容已有客户端；现在表示账号协议版本而非上游补丁。
                "core_patch": "fanqie-account-sync-v1",
                "cloud_progress_read": true,
                "cloud_progress_write": true,
                "paragraph_digg": true,
                "paragraph_publish": false,
                "paragraph_reply": false,
                "hongguo_history_read": true,
                "hongguo_favorite_write": true,
                "hongguo_progress_write": true
            }
        }),
    )
}

async fn app_progress(ctx: &Ctx, cookie: &str, report: &Value) -> Response {
    let book_id = match required_id(report.get("book_id")) {
        Some(id) => id,
        None => return failure(400, "书籍 ID 无效"),
    };
    let item_id = match required_id(report.get("item_id")) {
        Some(id) => id,
        None => return failure(400, "章节 ID 无效"),
    };
    let progress_rate = match report.get("progress_rate") {
        Some(Value::String(value)) => value.clone(),
        Some(Value::Number(value)) => value.to_string(),
        _ => return failure(400, "缺少全书进度"),
    };
    let rate = match progress_rate.parse::<f64>() {
        Ok(value) if value.is_finite() && (0.0..=1.0).contains(&value) => value,
        _ => return failure(400, "全书进度必须在 0..1"),
    };
    let read_timestamp_ms = report
        .get("read_timestamp_ms")
        .and_then(Value::as_i64)
        .unwrap_or(0);
    if !(1_600_000_000_000i64..=20_000_000_000_000).contains(&read_timestamp_ms) {
        return failure(400, "阅读时间戳无效");
    }
    let device = match ctx.pool.get().await {
        Ok(device) => device,
        Err(_) => return failure(503, "账号请求设备不可用"),
    };
    let mut url = match reqwest::Url::parse(&format!(
        "{APP_ORIGIN}/reading/bookapi/read_progress/upload/v1/"
    )) {
        Ok(url) => url,
        Err(_) => return failure(500, "进度接口配置无效"),
    };
    url.query_pairs_mut().extend_pairs([
        ("aid", "1967"),
        ("app_name", "novelapp"),
        ("device_platform", "android"),
        ("version_code", "73932"),
        ("version_name", "7.3.9.32"),
        ("device_id", device.device_id.as_str()),
        ("iid", device.install_id.as_str()),
    ]);
    let body = serde_json::to_vec(&json!({
        "books": [{
            "book_id": book_id,
            "item_id": item_id,
            "progress_rate": format!("{rate:.4}"),
            "read_timestamp_ms": read_timestamp_ms,
            "book_type": 0,
        }],
        "write_mode": 1,
    }))
    .unwrap_or_default();
    let mut headers = Manager::new().generate_headers(url.query().unwrap_or(""), Some(&body));
    headers.push(("Cookie".into(), cookie.to_string()));
    headers.push((
        "User-Agent".into(),
        crate::upstream::client::DEFAULT_USER_AGENT.into(),
    ));
    headers.push((
        "Content-Type".into(),
        "application/json; charset=utf-8".into(),
    ));
    let client = match account_transport() {
        Ok(client) => client,
        Err(_) => return failure(503, "无法初始化进度连接"),
    };
    match client
        .request_body_bounded("POST", url.as_str(), &headers, body, LIMIT)
        .await
    {
        Ok(upstream) => {
            let payload: Value = serde_json::from_slice(&upstream.body)
                .unwrap_or_else(|_| json!({"non_json": true, "bytes": upstream.body.len()}));
            response(
                200,
                json!({
                    "code": 0,
                    "upstream_status": upstream.status,
                    "payload": payload
                }),
            )
        }
        Err(_) => failure(502, "进度上报请求失败"),
    }
}

async fn app_digg(ctx: &Ctx, cookie: &str, input: &Value) -> Response {
    let comment_id = match required_id(input.get("comment_id")) {
        Some(id) => id,
        None => return failure(400, "评论 ID 无效"),
    };
    let book_id = match required_id(input.get("book_id")) {
        Some(id) => id,
        None => return failure(400, "书籍 ID 无效"),
    };
    let liked = match input.get("liked").and_then(Value::as_bool) {
        Some(value) => value,
        None => return failure(400, "缺少点赞状态"),
    };
    let device = match ctx.pool.get().await {
        Ok(device) => device,
        Err(_) => return failure(503, "账号请求设备不可用"),
    };
    let mut url =
        match reqwest::Url::parse(&format!("{APP_ORIGIN}/reading/ugc/novel_comment/digg/v")) {
            Ok(url) => url,
            Err(_) => return failure(500, "点赞接口配置无效"),
        };
    url.query_pairs_mut().extend_pairs([
        ("aid", "1967"),
        ("app_name", "novelapp"),
        ("device_platform", "android"),
        ("version_code", "73932"),
        ("version_name", "7.3.9.32"),
        ("device_id", device.device_id.as_str()),
        ("iid", device.install_id.as_str()),
    ]);
    let body = serde_json::to_vec(&json!({
        "comment_id": comment_id,
        "book_id": book_id,
        "digg_type": if liked { 1 } else { 3 },
        "target_type": 1,
        "service_id": 1,
    }))
    .unwrap_or_default();
    let mut headers = Manager::new().generate_headers(url.query().unwrap_or(""), Some(&body));
    headers.push(("Cookie".into(), cookie.to_string()));
    headers.push((
        "User-Agent".into(),
        crate::upstream::client::DEFAULT_USER_AGENT.into(),
    ));
    headers.push((
        "Content-Type".into(),
        "application/json; charset=utf-8".into(),
    ));
    let client = match account_transport() {
        Ok(client) => client,
        Err(_) => return failure(503, "无法初始化点赞连接"),
    };
    match client
        .request_body_bounded("POST", url.as_str(), &headers, body, LIMIT)
        .await
    {
        Ok(upstream) => {
            let payload: Value = serde_json::from_slice(&upstream.body)
                .unwrap_or_else(|_| json!({"non_json": true, "bytes": upstream.body.len()}));
            response(
                200,
                json!({
                    "code": 0,
                    "upstream_status": upstream.status,
                    "payload": payload
                }),
            )
        }
        Err(_) => failure(502, "点赞请求失败"),
    }
}

pub async fn handle(ctx: &Ctx, req: &Request, action: &str) -> Response {
    if req.method != "POST" || !req.query.is_empty() {
        let mut result = failure(405, "仅支持 POST");
        result.headers.push(("allow".into(), "POST".into()));
        return result;
    }
    if req.body.len() > 32 * 1024 {
        return failure(400, "请求体过大");
    }
    let input: Value = match serde_json::from_slice(&req.body) {
        Ok(value) => value,
        Err(_) => return failure(400, "JSON 无效"),
    };
    let cookie = input
        .get("cookie")
        .and_then(Value::as_str)
        .unwrap_or("")
        .trim();
    if !valid_cookie(cookie) {
        return failure(400, "未取得有效登录态，请重新登录");
    }
    match action {
        "progress" => match input.get("report") {
            Some(report @ Value::Object(_)) => app_progress(ctx, cookie, report).await,
            _ => failure(400, "缺少进度对象"),
        },
        "digg" => app_digg(ctx, cookie, &input).await,
        _ => failure(404, "未知账号动作"),
    }
}
