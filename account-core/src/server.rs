//! Loopback-only HTTP adapter for the fixed account allowlist.
//!
//! Every request, including unknown paths, requires the per-launch bearer
//! token. Host/Origin checks block DNS rebinding and cross-site form posts.

use std::sync::Arc;
use std::time::Duration;

use axum::body::Body;
use axum::extract::State;
use axum::http::{header, HeaderMap, HeaderValue, StatusCode};
use axum::response::{IntoResponse, Response};
use axum::Router;
use rand::RngCore;
use serde_json::json;

use crate::dispatch::{dispatch, Request, ResponseBody};
use crate::endpoints::Server;

pub const MAX_REQUEST_BODY: usize = crate::dispatch::ACCOUNT_REQUEST_BODY_LIMIT;
const REQUEST_TIMEOUT: Duration = Duration::from_secs(65);

pub struct LoopbackHandle {
    pub port: u16,
    pub token: String,
    pub task: tokio::task::JoinHandle<()>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum ListenMode {
    #[default]
    Loopback,
    Lan,
}

#[derive(Clone)]
struct AppState {
    server: Arc<Server>,
    port: u16,
    token: String,
}

pub async fn serve(
    server: Arc<Server>,
    port: u16,
    mode: ListenMode,
) -> Result<LoopbackHandle, String> {
    serve_with_options(server, port, mode, true).await
}

pub async fn serve_with_options(
    server: Arc<Server>,
    port: u16,
    mode: ListenMode,
    // Standalone builds never expose the ordinary router, regardless of
    // this compatibility argument.
    _account_only: bool,
) -> Result<LoopbackHandle, String> {
    if mode != ListenMode::Loopback {
        return Err("account-core only supports loopback listeners".to_string());
    }
    let listener = tokio::net::TcpListener::bind((std::net::Ipv4Addr::LOCALHOST, port))
        .await
        .map_err(|error| format!("listen 127.0.0.1:{port}: {error}"))?;
    let local = listener.local_addr().map_err(|e| e.to_string())?;
    let mut entropy = [0u8; 32];
    rand::rngs::OsRng
        .try_fill_bytes(&mut entropy)
        .map_err(|_| "session entropy unavailable")?;
    let token = hex::encode(entropy);
    let state = AppState {
        server,
        port: local.port(),
        token: token.clone(),
    };
    let app = Router::new().fallback(handler).with_state(state);
    let task = tokio::spawn(async move {
        let _ = axum::serve(listener, app).await;
    });
    Ok(LoopbackHandle {
        port: local.port(),
        token,
        task,
    })
}

fn authority_is_own(authority: &str, port: u16) -> bool {
    let Some((host, actual)) = authority.rsplit_once(':') else {
        return false;
    };
    actual.parse::<u16>().ok() == Some(port)
        && (host == "127.0.0.1" || host.eq_ignore_ascii_case("localhost"))
}

fn origin_is_own(origin: &str, port: u16) -> bool {
    origin
        .get(..7)
        .is_some_and(|scheme| scheme.eq_ignore_ascii_case("http://"))
        && authority_is_own(&origin[7..], port)
}

fn host_origin_ok(headers: &HeaderMap, port: u16) -> bool {
    let host = headers
        .get(header::HOST)
        .and_then(|v| v.to_str().ok())
        .is_some_and(|host| authority_is_own(host, port));
    if !host {
        return false;
    }
    match headers.get(header::ORIGIN) {
        None => true,
        Some(origin) => origin
            .to_str()
            .is_ok_and(|origin| origin_is_own(origin, port)),
    }
}

fn token_eq(actual: &str, expected: &str) -> bool {
    if actual.len() != expected.len() {
        return false;
    }
    let mut difference = 0u8;
    for (a, b) in actual.bytes().zip(expected.bytes()) {
        difference |= a ^ b;
    }
    difference == 0
}

fn refuse(status: StatusCode, message: &str) -> Response {
    let body = serde_json::to_vec(&json!({"success": false, "error": message}))
        .unwrap_or_else(|_| b"{}".to_vec());
    Response::builder()
        .status(status)
        .header(header::CONTENT_TYPE, "application/json; charset=utf-8")
        .header(header::CACHE_CONTROL, "no-store")
        .header(header::REFERRER_POLICY, "no-referrer")
        .header("x-content-type-options", "nosniff")
        .body(Body::from(body))
        .unwrap_or_else(|_| status.into_response())
}

async fn handler(State(state): State<AppState>, req: axum::extract::Request) -> Response {
    if state.server.lifetime.is_cancelled() {
        return refuse(StatusCode::SERVICE_UNAVAILABLE, "server stopped");
    }
    let work = handle_request(state.clone(), req);
    tokio::select! {
        result = tokio::time::timeout(REQUEST_TIMEOUT, work) => match result {
            Ok(response) => response,
            Err(_) => refuse(StatusCode::GATEWAY_TIMEOUT, "request deadline exceeded"),
        },
        _ = state.server.lifetime.cancelled() => refuse(StatusCode::SERVICE_UNAVAILABLE, "server stopped"),
    }
}

async fn handle_request(state: AppState, req: axum::extract::Request) -> Response {
    if !host_origin_ok(req.headers(), state.port) {
        return refuse(StatusCode::FORBIDDEN, "host or origin not allowed");
    }
    let authorized = req
        .headers()
        .get(header::AUTHORIZATION)
        .and_then(|value| value.to_str().ok())
        .is_some_and(|value| {
            value
                .strip_prefix("Bearer ")
                .is_some_and(|token| token_eq(token, &state.token))
        });
    if !authorized {
        return refuse(StatusCode::UNAUTHORIZED, "session required");
    }

    let request_path = req.uri().path().to_string();
    if !crate::dispatch::is_account_route(&request_path) {
        return refuse(StatusCode::NOT_FOUND, "not found");
    }
    let limit = match crate::dispatch::request_body_limit(&request_path) {
        Some(limit) => limit,
        None => 0,
    };
    let declared = req
        .headers()
        .get(header::CONTENT_LENGTH)
        .and_then(|v| v.to_str().ok())
        .and_then(|v| v.parse::<usize>().ok());
    if declared.is_some_and(|length| length > limit) {
        return refuse(StatusCode::PAYLOAD_TOO_LARGE, "request body too large");
    }
    let (parts, body) = req.into_parts();
    let body = if limit == 0 {
        // Capabilities is a GET; do not retain a body. Axum drops it on return.
        Vec::new()
    } else {
        match axum::body::to_bytes(body, limit).await {
            Ok(bytes) => bytes.to_vec(),
            Err(_) => return refuse(StatusCode::PAYLOAD_TOO_LARGE, "request body too large"),
        }
    };
    let headers: Vec<(String, String)> = parts
        .headers
        .iter()
        .map(|(name, value)| {
            (
                name.as_str().to_string(),
                String::from_utf8_lossy(value.as_bytes()).into_owned(),
            )
        })
        .collect();
    let request = Request {
        method: parts.method.to_string(),
        path: request_path,
        query: parts.uri.query().unwrap_or("").to_string(),
        body,
        headers,
    };
    let response = dispatch(&state.server, &request).await;
    let status = StatusCode::from_u16(response.status).unwrap_or(StatusCode::INTERNAL_SERVER_ERROR);
    let mut builder = Response::builder()
        .status(status)
        .header(header::REFERRER_POLICY, "no-referrer")
        .header(header::CACHE_CONTROL, "no-store")
        .header("x-content-type-options", "nosniff")
        .header(
            header::CONTENT_TYPE,
            HeaderValue::from_str(&response.content_type)
                .unwrap_or_else(|_| HeaderValue::from_static("application/json")),
        );
    for (name, value) in response.headers {
        if let (Ok(name), Ok(value)) = (
            header::HeaderName::from_bytes(name.as_bytes()),
            HeaderValue::from_str(&value),
        ) {
            builder = builder.header(name, value);
        }
    }
    match response.body {
        ResponseBody::Bytes(bytes) => builder
            .body(Body::from(bytes))
            .unwrap_or_else(|_| StatusCode::INTERNAL_SERVER_ERROR.into_response()),
    }
}
