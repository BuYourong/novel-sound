//! Frozen account-only paragraph comment list adapter.
//!
//! Only the account handler is present; publishing, replying, book reviews,
//! playlet comments and danmaku are intentionally absent.

use futures::future::BoxFuture;
use serde_json::{json, Value};

use crate::endpoints::base::{
    dragon_read_json_headers, reading724_params, Upstream, UpstreamMode, UpstreamRequestSpec,
    HOST_FQNOVEL,
};
use crate::endpoints::util::{int_default, raw_json};
use crate::endpoints::{Ctx, Params};
use crate::error::{ApiError, ApiResult};

const BOOK_REVIEWS_PATH: &str = "/novel/commentapi/comment/list/";

fn go_path_escape(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for b in s.bytes() {
        match b {
            b'A'..=b'Z'
            | b'a'..=b'z'
            | b'0'..=b'9'
            | b'-'
            | b'_'
            | b'.'
            | b'~'
            | 0x24
            | 0x26
            | 0x2B
            | 0x3A
            | 0x3D
            | 0x40 => out.push(b as char),
            _ => out.push_str(&format!("%{b:02X}")),
        }
    }
    out
}

pub fn handle_book_reviews_account<'a>(
    ctx: &'a Ctx,
    params: &'a Params,
    cookie: &'a str,
) -> BoxFuture<'a, ApiResult<Value>> {
    Box::pin(async move {
        let book_id = params.get_str("book_id");
        let group_id = params.get_str("group_id");
        if book_id.is_empty() || group_id.is_empty() {
            return Err(ApiError::BadRequest("缺少书籍或章节 ID".to_string()));
        }
        let business = json!({
            "book_id": book_id,
            "comment_sort_debug": false,
            "end_offset_time": 0,
            "fold_type": int_default(&params.get_str("fold_type"), 1),
            "item_count": 0,
            "item_version": params.get_str("item_version"),
            "max_item_count": 0,
            "need_danmaku_occlusion_face_data": false,
            "para_index": int_default(&params.get_str("para_index"), 0),
            "playlet_item_duration": 0,
            "read_item_count": 0,
            "req_type": 0,
            "start_offset_time": 0,
            "need_count": params.get_str("cursor").is_empty(),
        });
        let mut body = json!({
            "business_param": business,
            "comment_source": int_default(&params.get_str("comment_source"), 2),
            "comment_type": int_default(&params.get_str("comment_type"), 1),
            "count": int_default(&params.get_str("count"), 20),
            "group_id": group_id,
            "group_type": int_default(&params.get_str("group_type"), 15),
            "server_channel": int_default(&params.get_str("server_channel"), 38),
            "sort": 1,
        });
        let cursor = params.get_str("cursor");
        if !cursor.is_empty() {
            body["cursor"] = json!(cursor);
        }
        let body = serde_json::to_vec(&body).map_err(|e| ApiError::Internal(e.to_string()))?;
        let mut headers = dragon_read_json_headers();
        headers.push(("Cookie".to_string(), cookie.to_string()));
        let raw = Upstream::new(ctx.up.clone())
            .raw(&UpstreamRequestSpec {
                mode: UpstreamMode::DeviceSigned,
                method: Some("POST".to_string()),
                host: HOST_FQNOVEL.to_string(),
                path: format!("{BOOK_REVIEWS_PATH}{}/v1", go_path_escape(&group_id)),
                params: reading724_params(),
                body: Some(body),
                headers,
                ..Default::default()
            })
            .await?;
        raw_json(&raw)
    })
}
