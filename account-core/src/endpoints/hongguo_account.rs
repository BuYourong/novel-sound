//! 红果短剧账号的云端历史、视频收藏与受限进度写入。
//!
//! 不实现点赞或账号资料。Cookie 仅从本地 POST body 读取，错误响应
//! 不回显请求头、设备标识或账号信息。

use md5::{Digest, Md5};
use serde::Deserialize;
use serde_json::{json, Value};

use crate::dispatch::{Request, Response};
use crate::endpoints::Ctx;
use crate::upstream::http::account_transport;

const ORIGIN: &str = "https://api5-normal-sinfonlinea.fqnovel.com";
const HISTORY_PATH: &str = "/reading/bookapi/read_progress/list/v1/";
const FAVORITES_PATH: &str = "/reading/bookapi/bookshelf/video/list/v1/";
const FAVORITE_UPDATE_PATH: &str = "/reading/bookapi/bookshelf/video/update/v1/";
const UPLOAD_PATH: &str = "/reading/bookapi/read_progress/upload/v1/";
const RESPONSE_LIMIT: usize = 4 * 1024 * 1024;
const USER_AGENT: &str =
    "com.phoenix.read/72232 (Linux; U; Android 16; zh_CN; 25053RT47C; Build/BP2A.250605.031.A3)";

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct HistoryRequest {
    cookie: String,
    #[serde(default = "default_limit")]
    limit: u32,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct FavoritesRequest {
    cookie: String,
    #[serde(default)]
    target_user_id: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct FavoriteUpdateRequest {
    cookie: String,
    series_id: String,
    collected: bool,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct UploadRequest {
    cookie: String,
    report: Value,
}

fn default_limit() -> u32 {
    50
}

fn response(status: u16, payload: Value) -> Response {
    let mut response = Response::json(status, &payload);
    response
        .headers
        .push(("cache-control".into(), "no-store".into()));
    response
}

fn failure(status: u16, message: &str) -> Response {
    response(status, json!({"success": false, "error": message}))
}

fn valid_cookie(cookie: &str) -> bool {
    cookie.len() <= 12 * 1024
        && cookie.bytes().all(|b| (0x20..=0x7e).contains(&b))
        && cookie.split(';').any(|part| {
            part.trim().split_once('=').is_some_and(|(key, value)| {
                matches!(key, "sessionid" | "sessionid_ss" | "sid_tt") && !value.is_empty()
            })
        })
}

fn required_id(report: &Value, field: &str) -> Option<String> {
    let id = report.get(field)?.as_str()?;
    if (1..=30).contains(&id.len()) && id.bytes().all(|b| b.is_ascii_digit()) {
        Some(id.to_string())
    } else {
        None
    }
}

fn integer(report: &Value, field: &str, min: i64, max: i64) -> Option<i64> {
    let value = report.get(field)?.as_i64()?;
    (min..=max).contains(&value).then_some(value)
}

/// 上传字段采用白名单重组，丢弃调用方额外提供的 URL、设备和书签字段。
fn upload_body(report: &Value) -> Result<Vec<u8>, &'static str> {
    let book_id = required_id(report, "book_id").ok_or("短剧 ID 无效")?;
    let item_id = required_id(report, "item_id").ok_or("剧集 ID 无效")?;
    let vid_index = integer(report, "vid_index", 1, 100_000).ok_or("剧集序号无效")?;
    let position = integer(report, "current_play_time", 0, 4 * 3_600_000).ok_or("播放位置无效")?;
    let duration = integer(report, "current_total_time", 0, 8 * 3_600_000).ok_or("剧集时长无效")?;
    let episode_count = integer(report, "episode_count", 0, 100_000).unwrap_or(0);
    let timestamp = integer(
        report,
        "read_timestamp_ms",
        1_600_000_000_000,
        20_000_000_000_000,
    )
    .ok_or("观看时间戳无效")?;
    // 本地契约统一使用 0..10000，只有发往红果时才转换成 0..1。
    let progress = integer(report, "progress", 0, 10_000).ok_or("播放进度无效")?;
    let rate = progress as f64 / 10_000.0;
    if report.get("book_type").and_then(Value::as_i64) != Some(2) {
        return Err("红果进度类型无效");
    }
    let entry = json!({
        "book_id": book_id,
        "item_id": item_id,
        "vid_index": vid_index,
        "current_play_time": position,
        "current_total_time": duration,
        "episode_count": episode_count,
        "read_timestamp_ms": timestamp,
        "book_type": 2,
        "progress_rate": format!("{rate:.6}"),
        "player_cumulative_total_duration": position,
    });
    serde_json::to_vec(&json!({"books": [entry], "write_mode": 1})).map_err(|_| "进度请求编码失败")
}

pub async fn upload(req: &Request) -> Response {
    if req.method != "POST" || !req.query.is_empty() {
        return failure(405, "红果进度仅支持 POST 本地请求");
    }
    if req.body.len() > crate::dispatch::ACCOUNT_REQUEST_BODY_LIMIT {
        return failure(400, "红果进度请求过大");
    }
    let input: UploadRequest = match serde_json::from_slice(&req.body) {
        Ok(input) => input,
        Err(_) => return failure(400, "红果进度参数无效"),
    };
    if !valid_cookie(&input.cookie) {
        return failure(400, "未取得有效的红果登录态，请重新登录");
    }
    let body = match upload_body(&input.report) {
        Ok(body) => body,
        Err(message) => return failure(400, message),
    };
    let mut url = match url::Url::parse(&format!("{ORIGIN}{UPLOAD_PATH}")) {
        Ok(url) => url,
        Err(_) => return failure(500, "红果进度接口配置无效"),
    };
    url.query_pairs_mut().extend_pairs([
        ("aid", "8662"),
        ("app_name", "novelread"),
        ("device_platform", "android"),
        ("version_code", "72232"),
        ("version_name", "7.2.2.32"),
    ]);
    let client = match account_transport() {
        Ok(client) => client,
        Err(_) => return failure(503, "无法初始化红果进度连接"),
    };
    let headers = vec![
        ("Cookie".to_string(), input.cookie.clone()),
        ("User-Agent".to_string(), USER_AGENT.to_string()),
        ("Accept".to_string(), "application/json".to_string()),
        (
            "Content-Type".to_string(),
            "application/json; charset=UTF-8".to_string(),
        ),
        (
            "x-ss-stub".to_string(),
            hex::encode_upper(Md5::digest(&body)),
        ),
    ];
    let upstream = match client
        .request_body_bounded("POST", url.as_str(), &headers, body, RESPONSE_LIMIT)
        .await
    {
        Ok(result) => result,
        Err(_) => return failure(502, "无法上报红果观看进度，请稍后重试"),
    };
    let payload: Value = match serde_json::from_slice(&upstream.body) {
        Ok(payload) => payload,
        Err(_) => return failure(502, "红果进度响应不是受支持的 JSON"),
    };
    response(
        200,
        json!({
            "code": 0,
            "upstream_status": upstream.status,
            "payload": payload,
        }),
    )
}

/// 读取当前账号的短剧追剧收藏。只允许数字用户 ID，且不接受 URL 覆盖。
pub async fn favorites(req: &Request) -> Response {
    if req.method != "POST" || !req.query.is_empty() {
        return failure(405, "红果收藏仅支持 POST 本地请求");
    }
    if req.body.len() > crate::dispatch::ACCOUNT_REQUEST_BODY_LIMIT {
        return failure(400, "红果收藏请求过大");
    }
    let input: FavoritesRequest = match serde_json::from_slice(&req.body) {
        Ok(input) => input,
        Err(_) => return failure(400, "红果收藏参数无效"),
    };
    let cookie = input.cookie.trim();
    if !valid_cookie(cookie) {
        return failure(400, "未取得有效的红果登录态，请重新登录");
    }
    if !input.target_user_id.is_empty()
        && (!(1..=30).contains(&input.target_user_id.len())
            || !input.target_user_id.bytes().all(|b| b.is_ascii_digit()))
    {
        return failure(400, "红果用户 ID 无效");
    }

    let mut url = match url::Url::parse(&format!("{ORIGIN}{FAVORITES_PATH}")) {
        Ok(url) => url,
        Err(_) => return failure(500, "红果收藏接口配置无效"),
    };
    url.query_pairs_mut().extend_pairs([
        ("aid", "8662"),
        ("app_name", "novelread"),
        ("device_platform", "android"),
        ("version_code", "72232"),
        ("version_name", "7.2.2.32"),
    ]);
    if !input.target_user_id.is_empty() {
        url.query_pairs_mut()
            .append_pair("target_user_id", &input.target_user_id);
    }
    let client = match account_transport() {
        Ok(client) => client,
        Err(_) => return failure(503, "无法初始化红果收藏连接"),
    };
    let headers = vec![
        ("Cookie".to_string(), cookie.to_string()),
        ("User-Agent".to_string(), USER_AGENT.to_string()),
        ("Accept".to_string(), "application/json".to_string()),
    ];
    let upstream = match client
        .request_bounded("GET", url.as_str(), &headers, RESPONSE_LIMIT)
        .await
    {
        Ok(result) => result,
        Err(_) => return failure(502, "无法读取红果收藏，请稍后重试"),
    };
    let payload: Value = match serde_json::from_slice(&upstream.body) {
        Ok(payload) => payload,
        Err(_) => return failure(502, "红果收藏响应不是受支持的 JSON"),
    };
    response(
        200,
        json!({
            "code": 0,
            "upstream_status": upstream.status,
            "payload": payload,
        }),
    )
}

/// 新增或取消一部短剧追剧。code=0 只表示受理，调用方必须重新读取列表确认。
pub async fn update_favorite(req: &Request) -> Response {
    if req.method != "POST" || !req.query.is_empty() {
        return failure(405, "红果收藏更新仅支持 POST 本地请求");
    }
    if req.body.len() > crate::dispatch::ACCOUNT_REQUEST_BODY_LIMIT {
        return failure(400, "红果收藏更新请求过大");
    }
    let input: FavoriteUpdateRequest = match serde_json::from_slice(&req.body) {
        Ok(input) => input,
        Err(_) => return failure(400, "红果收藏更新参数无效"),
    };
    let cookie = input.cookie.trim();
    if !valid_cookie(cookie) {
        return failure(400, "未取得有效的红果登录态，请重新登录");
    }
    if !(1..=30).contains(&input.series_id.len())
        || !input.series_id.bytes().all(|b| b.is_ascii_digit())
    {
        return failure(400, "红果剧集 ID 无效");
    }

    let modify_time = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|duration| duration.as_millis().min(i64::MAX as u128) as i64)
        .unwrap_or(0);
    let operate_type = if input.collected { 0 } else { 1 };
    let mut entry = json!({
        "book_id": input.series_id,
        "book_type": 2,
        "modify_time": modify_time,
        "video_shelf_operate_type": operate_type,
    });
    if input.collected {
        entry["shark_extra"] = json!({
            "enter_from": "MainFragmentActivity",
            "previous_page": "",
            "page_list": "MainFragmentActivity",
            "is_active_behavior": "true",
            "inactive_type": "0"
        });
    } else {
        entry["group_name"] = json!("");
    }
    let body = match serde_json::to_vec(&json!({
        "is_cancelled": false,
        "update_bookshelf_video_list": [entry],
    })) {
        Ok(body) => body,
        Err(_) => return failure(500, "红果收藏请求编码失败"),
    };

    let mut url = match url::Url::parse(&format!("{ORIGIN}{FAVORITE_UPDATE_PATH}")) {
        Ok(url) => url,
        Err(_) => return failure(500, "红果收藏更新接口配置无效"),
    };
    url.query_pairs_mut().extend_pairs([
        ("aid", "8662"),
        ("app_name", "novelread"),
        ("device_platform", "android"),
        ("version_code", "72232"),
        ("version_name", "7.2.2.32"),
    ]);
    let client = match account_transport() {
        Ok(client) => client,
        Err(_) => return failure(503, "无法初始化红果收藏更新连接"),
    };
    let headers = vec![
        ("Cookie".to_string(), cookie.to_string()),
        ("User-Agent".to_string(), USER_AGENT.to_string()),
        ("Accept".to_string(), "application/json".to_string()),
        (
            "Content-Type".to_string(),
            "application/json; charset=UTF-8".to_string(),
        ),
        (
            "x-ss-stub".to_string(),
            hex::encode_upper(Md5::digest(&body)),
        ),
    ];
    let upstream = match client
        .request_body_bounded("POST", url.as_str(), &headers, body, RESPONSE_LIMIT)
        .await
    {
        Ok(result) => result,
        Err(_) => return failure(502, "红果收藏更新结果不确定，请稍后回读确认"),
    };
    let payload: Value = match serde_json::from_slice(&upstream.body) {
        Ok(payload) => payload,
        Err(_) => return failure(502, "红果收藏更新响应不是受支持的 JSON"),
    };
    response(
        200,
        json!({
            "code": 0,
            "upstream_status": upstream.status,
            "payload": payload,
        }),
    )
}

/// 只接受固定的红果历史 POST；调用方不能传 URL、上游路径或任意查询参数。
pub async fn handle(ctx: &Ctx, req: &Request) -> Response {
    let _ = ctx;
    if req.method != "POST" || !req.query.is_empty() {
        return failure(405, "红果历史仅支持 POST 本地请求");
    }
    if req.body.len() > crate::dispatch::ACCOUNT_REQUEST_BODY_LIMIT {
        return failure(400, "红果历史请求过大");
    }
    let input: HistoryRequest = match serde_json::from_slice(&req.body) {
        Ok(input) => input,
        Err(_) => return failure(400, "红果历史参数无效"),
    };
    let cookie = input.cookie.trim();
    if !valid_cookie(cookie) {
        return failure(400, "未取得有效的红果登录态，请重新登录");
    }
    if !(1..=50).contains(&input.limit) {
        return failure(400, "红果历史数量超出允许范围");
    }

    let mut url = match url::Url::parse(&format!("{ORIGIN}{HISTORY_PATH}")) {
        Ok(url) => url,
        Err(_) => return failure(500, "红果历史接口配置无效"),
    };
    url.query_pairs_mut().extend_pairs([
        ("aid", "8662"),
        ("app_name", "novelread"),
        ("device_platform", "android"),
        ("version_code", "72232"),
        ("version_name", "7.2.2.32"),
        ("book_types", "2"),
        ("limit", input.limit.to_string().as_str()),
    ]);
    let client = match account_transport() {
        Ok(client) => client,
        Err(_) => return failure(503, "无法初始化红果历史连接"),
    };
    let headers = vec![
        ("Cookie".to_string(), cookie.to_string()),
        ("User-Agent".to_string(), USER_AGENT.to_string()),
        ("Accept".to_string(), "application/json".to_string()),
    ];
    let upstream = match client
        .request_bounded("GET", url.as_str(), &headers, RESPONSE_LIMIT)
        .await
    {
        Ok(result) => result,
        Err(_) => return failure(502, "无法读取红果云端历史，请稍后重试"),
    };
    let payload: Value = match serde_json::from_slice(&upstream.body) {
        Ok(payload) => payload,
        Err(_) => return failure(502, "红果历史响应不是受支持的 JSON"),
    };
    response(
        200,
        json!({
            "code": 0,
            "upstream_status": upstream.status,
            "payload": payload,
        }),
    )
}
