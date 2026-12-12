//! Fixed allowlist dispatcher for the standalone account component.
//!
//! There is deliberately no generic router: unknown paths, ordinary content
//! APIs, static files and `/health` never reach an upstream handler.

use serde_json::json;

use crate::endpoints::Server;
use crate::error::ApiError;

#[derive(Debug, Clone, Default)]
pub struct Request {
    pub method: String,
    pub path: String,
    pub query: String,
    pub body: Vec<u8>,
    pub headers: Vec<(String, String)>,
}

impl Request {
    pub fn header(&self, name: &str) -> Option<&str> {
        self.headers
            .iter()
            .find(|(k, _)| k.eq_ignore_ascii_case(name))
            .map(|(_, v)| v.as_str())
    }
}

#[derive(Debug, Clone)]
pub enum ResponseBody {
    Bytes(Vec<u8>),
}

#[derive(Debug, Clone)]
pub struct Response {
    pub status: u16,
    pub content_type: String,
    pub headers: Vec<(String, String)>,
    pub body: ResponseBody,
}

const JSON_CT: &str = "application/json; charset=utf-8";

impl Response {
    pub fn json(status: u16, value: &serde_json::Value) -> Self {
        Response {
            status,
            content_type: JSON_CT.to_string(),
            headers: Vec::new(),
            body: ResponseBody::Bytes(serde_json::to_vec(value).unwrap_or_default()),
        }
    }

    pub fn text(status: u16, content_type: impl Into<String>, body: Vec<u8>) -> Self {
        Response {
            status,
            content_type: content_type.into(),
            headers: Vec::new(),
            body: ResponseBody::Bytes(body),
        }
    }

    pub fn not_found(message: String) -> Self {
        Response::json(404, &json!({ "success": false, "error": message }))
    }

    pub async fn into_bytes(self) -> Result<Vec<u8>, String> {
        match self.body {
            ResponseBody::Bytes(bytes) => Ok(bytes),
        }
    }
}

const ACCOUNT_HISTORY_PATH: &str = "/api/v1/account/fanqie/history";
const ACCOUNT_LIBRARY_PATH: &str = "/api/v1/account/fanqie/library";
const ACCOUNT_PROGRESS_PATH: &str = "/api/v1/account/fanqie/progress";
const ACCOUNT_DIGG_PATH: &str = "/api/v1/account/fanqie/digg";
const ACCOUNT_COMMENTS_PATH: &str = "/api/v1/account/fanqie/paragraph-comments";
const ACCOUNT_CAPABILITIES_PATH: &str = "/api/v1/account/fanqie/capabilities";
const HONGGUO_HISTORY_PATH: &str = "/api/v1/account/hongguo/history";
const HONGGUO_FAVORITES_PATH: &str = "/api/v1/account/hongguo/favorites";
const HONGGUO_FAVORITE_UPDATE_PATH: &str = "/api/v1/account/hongguo/favorites/update";
const HONGGUO_PROGRESS_PATH: &str = "/api/v1/account/hongguo/progress";

pub const ACCOUNT_REQUEST_BODY_LIMIT: usize = 16 * 1024;

pub fn request_body_limit(path: &str) -> Option<usize> {
    match path {
        ACCOUNT_HISTORY_PATH
        | ACCOUNT_LIBRARY_PATH
        | ACCOUNT_PROGRESS_PATH
        | ACCOUNT_DIGG_PATH
        | ACCOUNT_COMMENTS_PATH
        | ACCOUNT_CAPABILITIES_PATH
        | HONGGUO_HISTORY_PATH
        | HONGGUO_FAVORITES_PATH
        | HONGGUO_FAVORITE_UPDATE_PATH
        | HONGGUO_PROGRESS_PATH => Some(ACCOUNT_REQUEST_BODY_LIMIT),
        _ => None,
    }
}

pub fn is_account_route(path: &str) -> bool {
    matches!(
        path,
        ACCOUNT_HISTORY_PATH
            | ACCOUNT_LIBRARY_PATH
            | ACCOUNT_PROGRESS_PATH
            | ACCOUNT_DIGG_PATH
            | ACCOUNT_COMMENTS_PATH
            | ACCOUNT_CAPABILITIES_PATH
            | HONGGUO_HISTORY_PATH
            | HONGGUO_FAVORITES_PATH
            | HONGGUO_FAVORITE_UPDATE_PATH
            | HONGGUO_PROGRESS_PATH
    )
}

pub fn requires_capability(path: &str) -> bool {
    matches!(
        path,
        ACCOUNT_PROGRESS_PATH
            | ACCOUNT_DIGG_PATH
            | ACCOUNT_COMMENTS_PATH
            | HONGGUO_FAVORITE_UPDATE_PATH
    )
}

fn method_not_allowed() -> Response {
    let mut response = Response::json(405, &json!({"success": false, "error": "仅支持 POST"}));
    response.headers.push(("allow".into(), "POST".into()));
    response
        .headers
        .push(("cache-control".into(), "no-store".into()));
    response
}

fn invalid_json() -> Response {
    let mut response = Response::json(400, &json!({"success": false, "error": "JSON 无效"}));
    response
        .headers
        .push(("cache-control".into(), "no-store".into()));
    response
}

/// Paragraph comments keep the frozen upstream body and signing behavior, but
/// never accept a cookie or device in the URL.
async fn paragraph_comments(ctx: &crate::endpoints::Ctx, req: &Request) -> Response {
    if req.method != "POST" || !req.query.is_empty() {
        return method_not_allowed();
    }
    if req.body.len() > ACCOUNT_REQUEST_BODY_LIMIT {
        return Response::json(413, &json!({"success": false, "error": "请求体过大"}));
    }
    let input = match serde_json::from_slice::<serde_json::Value>(&req.body) {
        Ok(value) if value.is_object() => value,
        _ => return invalid_json(),
    };
    let cookie = input
        .get("cookie")
        .and_then(serde_json::Value::as_str)
        .unwrap_or("")
        .trim();
    if !crate::endpoints::account_sync::valid_cookie(cookie) {
        return Response::json(400, &json!({"success": false, "error": "登录态无效"}));
    }
    let book_id = input
        .get("book_id")
        .and_then(serde_json::Value::as_str)
        .unwrap_or("");
    let group_id = input
        .get("group_id")
        .and_then(serde_json::Value::as_str)
        .unwrap_or("");
    if book_id.is_empty() || group_id.is_empty() {
        return Response::json(
            400,
            &json!({"success": false, "error": "缺少书籍或章节 ID"}),
        );
    }

    let mut params = crate::endpoints::Params::new();
    params.set("book_id", book_id);
    params.set("group_id", group_id);
    for key in [
        "group_type",
        "comment_source",
        "comment_type",
        "server_channel",
        "para_index",
        "item_version",
        "count",
        "cursor",
    ] {
        if let Some(value) = input.get(key) {
            let text = match value {
                serde_json::Value::String(value) => value.clone(),
                serde_json::Value::Number(value) => value.to_string(),
                _ => continue,
            };
            if text.len() <= 128 {
                params.set(key, text);
            }
        }
    }

    match crate::endpoints::comments::handle_book_reviews_account(ctx, &params, cookie).await {
        Ok(value) => {
            let mut response = Response::json(200, &value);
            response
                .headers
                .push(("cache-control".into(), "no-store".into()));
            response
        }
        Err(error) => error_response(&error),
    }
}

pub async fn dispatch(server: &Server, req: &Request) -> Response {
    let path = req.path.as_str();
    let ctx = &server.ctx;

    match path {
        ACCOUNT_HISTORY_PATH => crate::endpoints::account_history::handle(ctx, req).await,
        ACCOUNT_LIBRARY_PATH => crate::endpoints::account_library::handle(ctx, req).await,
        ACCOUNT_CAPABILITIES_PATH => crate::endpoints::account_sync::capabilities(),
        HONGGUO_HISTORY_PATH => crate::endpoints::hongguo_account::handle(ctx, req).await,
        HONGGUO_FAVORITES_PATH => crate::endpoints::hongguo_account::favorites(req).await,
        HONGGUO_FAVORITE_UPDATE_PATH => {
            crate::endpoints::hongguo_account::update_favorite(req).await
        }
        HONGGUO_PROGRESS_PATH => crate::endpoints::hongguo_account::upload(req).await,
        ACCOUNT_PROGRESS_PATH => crate::endpoints::account_sync::handle(ctx, req, "progress").await,
        ACCOUNT_DIGG_PATH => crate::endpoints::account_sync::handle(ctx, req, "digg").await,
        ACCOUNT_COMMENTS_PATH => paragraph_comments(ctx, req).await,
        _ => Response::not_found("not found".to_string()),
    }
}

pub fn error_response(error: &ApiError) -> Response {
    let mut response = Response::json(
        error.status(),
        &json!({"success": false, "error": error.message()}),
    );
    response
        .headers
        .push(("cache-control".into(), "no-store".into()));
    response
}
