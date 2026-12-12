mod common;

use common::{build_server, pool_json, TempDir};
use fq_account_core::dispatch::{
    dispatch, request_body_limit, Request, Response, ACCOUNT_REQUEST_BODY_LIMIT,
};
use fq_account_core::server::{serve_with_options, ListenMode};
use serde_json::{json, Value};

const FANQIE_POST: &[&str] = &[
    "/api/v1/account/fanqie/library",
    "/api/v1/account/fanqie/history",
    "/api/v1/account/fanqie/progress",
    "/api/v1/account/fanqie/paragraph-comments",
    "/api/v1/account/fanqie/digg",
];

const HONGGUO_POST: &[&str] = &[
    "/api/v1/account/hongguo/history",
    "/api/v1/account/hongguo/favorites",
    "/api/v1/account/hongguo/favorites/update",
    "/api/v1/account/hongguo/progress",
];

async fn response_json(response: Response) -> (u16, Value) {
    let status = response.status;
    let bytes = response.into_bytes().await.expect("response bytes");
    (
        status,
        serde_json::from_slice(&bytes).expect("json response"),
    )
}

fn post(path: &str, body: Value) -> Request {
    Request {
        method: "POST".into(),
        path: path.into(),
        body: serde_json::to_vec(&body).unwrap(),
        ..Default::default()
    }
}

#[tokio::test]
async fn capabilities_match_the_frozen_account_contract() {
    let dir = TempDir::new("capabilities");
    let server = build_server(&dir, &pool_json(1)).await;
    let (status, body) = response_json(
        dispatch(
            &server,
            &Request {
                method: "GET".into(),
                path: "/api/v1/account/fanqie/capabilities".into(),
                ..Default::default()
            },
        )
        .await,
    )
    .await;
    assert_eq!(status, 200);
    assert_eq!(body["data"]["cloud_progress_read"], true);
    assert_eq!(body["data"]["cloud_progress_write"], true);
    assert_eq!(body["data"]["paragraph_digg"], true);
    assert_eq!(body["data"]["paragraph_publish"], false);
    assert_eq!(body["data"]["paragraph_reply"], false);
    assert_eq!(body["data"]["hongguo_history_read"], true);
    assert_eq!(body["data"]["hongguo_favorite_write"], true);
    assert_eq!(body["data"]["hongguo_progress_write"], true);

    // The frozen dispatcher answered this static document before method/query
    // handling; keep that behavior for existing capability probes.
    let post_with_query = Request {
        method: "POST".into(),
        path: "/api/v1/account/fanqie/capabilities".into(),
        query: "probe=1".into(),
        ..Default::default()
    };
    assert_eq!(dispatch(&server, &post_with_query).await.status, 200);
}

#[tokio::test]
async fn real_loopback_authenticates_everything_and_exposes_only_the_allowlist() {
    let dir = TempDir::new("loopback");
    let server = build_server(&dir, &pool_json(1)).await;
    let handle = serve_with_options(server, 0, ListenMode::Loopback, true)
        .await
        .expect("listener");
    let origin = format!("http://127.0.0.1:{}", handle.port);
    let client = reqwest::Client::new();
    let capabilities = format!("{origin}/api/v1/account/fanqie/capabilities");

    let anonymous = client.get(&capabilities).send().await.unwrap();
    assert_eq!(anonymous.status(), 401);
    let unknown_anonymous = client
        .get(format!("{origin}/not-an-account-route"))
        .send()
        .await
        .unwrap();
    assert_eq!(unknown_anonymous.status(), 401);
    let bad_token = client
        .get(&capabilities)
        .bearer_auth("wrong-token")
        .send()
        .await
        .unwrap();
    assert_eq!(bad_token.status(), 401);

    for path in [
        "/health",
        "/",
        "/api/v1/books/100/detail",
        "/api/v1/account/fanqie/unknown",
        "/api/v1/account/hongguo/favorites/extra",
    ] {
        let response = client
            .get(format!("{origin}{path}"))
            .bearer_auth(&handle.token)
            .send()
            .await
            .unwrap();
        assert_eq!(response.status(), 404, "{path}");
    }

    let allowed = client
        .get(&capabilities)
        .bearer_auth(&handle.token)
        .send()
        .await
        .unwrap();
    assert_eq!(allowed.status(), 200);
    let capability_post = client
        .post(format!("{capabilities}?probe=1"))
        .bearer_auth(&handle.token)
        .json(&json!({}))
        .send()
        .await
        .unwrap();
    assert_eq!(capability_post.status(), 200);

    for path in FANQIE_POST.iter().chain(HONGGUO_POST) {
        let get = client
            .get(format!("{origin}{path}"))
            .bearer_auth(&handle.token)
            .send()
            .await
            .unwrap();
        assert_eq!(get.status(), 405, "GET {path}");

        let invalid = client
            .post(format!("{origin}{path}"))
            .bearer_auth(&handle.token)
            .json(&json!({}))
            .send()
            .await
            .unwrap();
        assert_eq!(invalid.status(), 400, "POST {{}} {path}");
        assert_eq!(invalid.headers().get("cache-control").unwrap(), "no-store");
    }

    let oversized = client
        .post(format!("{origin}/api/v1/account/fanqie/history"))
        .bearer_auth(&handle.token)
        .body(vec![b'x'; ACCOUNT_REQUEST_BODY_LIMIT + 1])
        .send()
        .await
        .unwrap();
    assert_eq!(oversized.status(), 413);

    handle.task.abort();
}

#[tokio::test]
async fn fanqie_validation_is_before_device_or_network_access() {
    let dir = TempDir::new("fanqie-validation");
    let server = build_server(&dir, &pool_json(1)).await;

    for path in FANQIE_POST {
        let get = Request {
            method: "GET".into(),
            path: (*path).into(),
            ..Default::default()
        };
        assert_eq!(dispatch(&server, &get).await.status, 405, "{path}");

        let malformed = Request {
            method: "POST".into(),
            path: (*path).into(),
            body: b"{not-json".to_vec(),
            ..Default::default()
        };
        assert_eq!(dispatch(&server, &malformed).await.status, 400, "{path}");

        let with_query = Request {
            method: "POST".into(),
            path: (*path).into(),
            query: "cookie=sessionid%3Dsecret".into(),
            body: serde_json::to_vec(&json!({})).unwrap(),
            ..Default::default()
        };
        let status = dispatch(&server, &with_query).await.status;
        assert!(status == 400 || status == 405, "{path} accepted query");
    }

    let progress = "/api/v1/account/fanqie/progress";
    let (status, body) = response_json(dispatch(&server, &post(progress, json!({}))).await).await;
    assert_eq!(status, 400);
    assert!(body["error"].as_str().unwrap().contains("登录"));

    let valid_cookie = "sessionid=test-session";
    for (path, body) in [
        (
            progress,
            json!({
                "cookie": valid_cookie,
                "report": {
                    "book_id": "100",
                    "item_id": "200",
                    "progress_rate": 1.0001,
                    "read_timestamp_ms": 1_796_544_351_000i64,
                    "book_type": 0
                }
            }),
        ),
        (
            "/api/v1/account/fanqie/digg",
            json!({"cookie": valid_cookie, "comment_id": "not-numeric"}),
        ),
        (
            "/api/v1/account/fanqie/paragraph-comments",
            json!({"cookie": valid_cookie, "book_id": "100"}),
        ),
        (
            "/api/v1/account/fanqie/history",
            json!({"cookie": valid_cookie}),
        ),
        (
            "/api/v1/account/fanqie/library",
            json!({"cookie": valid_cookie, "resource": "not-a-resource"}),
        ),
    ] {
        let (status, response) =
            response_json(dispatch(&server, &post(path, body.clone())).await).await;
        assert_eq!(status, 400, "{path}");
        let serialized = response.to_string();
        assert!(!serialized.contains(valid_cookie), "cookie echoed: {path}");
    }
}

#[tokio::test]
async fn fanqie_history_rejects_unsupported_time_cursor_instead_of_ignoring_it() {
    let dir = TempDir::new("history-cursor");
    let server = build_server(&dir, &pool_json(1)).await;
    let request = post(
        "/api/v1/account/fanqie/history",
        json!({
            "cookie": "sessionid=test-session",
            "offset": 20,
            "last_min_read_timestamp_ms": 1_765_000_000_000i64,
            "is_first_load": false
        }),
    );

    let response = dispatch(&server, &request).await;
    assert_eq!(response.status, 400);
}

#[tokio::test]
async fn hongguo_validation_rejects_url_overrides_and_bounds_values() {
    let dir = TempDir::new("hongguo-validation");
    let server = build_server(&dir, &pool_json(1)).await;
    let cookie = "sessionid=test-session";
    let history = "/api/v1/account/hongguo/history";
    let favorites = "/api/v1/account/hongguo/favorites";
    let update = "/api/v1/account/hongguo/favorites/update";
    let progress = "/api/v1/account/hongguo/progress";

    for path in HONGGUO_POST {
        assert!(request_body_limit(path).is_some());
        let get = Request {
            method: "GET".into(),
            path: (*path).into(),
            ..Default::default()
        };
        assert_eq!(dispatch(&server, &get).await.status, 405, "{path}");
    }

    for body in [
        json!({}),
        json!({"cookie": ""}),
        json!({"cookie": cookie, "limit": 0}),
        json!({"cookie": cookie, "limit": 51}),
        json!({"cookie": cookie, "url": "https://example.invalid"}),
    ] {
        assert_eq!(dispatch(&server, &post(history, body)).await.status, 400);
    }

    for body in [
        json!({}),
        json!({"cookie": ""}),
        json!({"cookie": cookie, "url": "https://example.invalid"}),
        json!({"cookie": cookie, "target_user_id": "../../etc/passwd"}),
    ] {
        assert_eq!(dispatch(&server, &post(favorites, body)).await.status, 400);
    }

    for body in [
        json!({}),
        json!({"cookie": "", "series_id": "1001", "collected": true}),
        json!({"cookie": cookie, "collected": true}),
        json!({"cookie": cookie, "series_id": "bad", "collected": true}),
        json!({"cookie": cookie, "series_id": "1001"}),
        json!({"cookie": cookie, "series_id": "1001", "collected": true, "url": "https://example.invalid"}),
        json!({"cookie": cookie, "series_id": "1001", "collected": true, "book_type": 1}),
    ] {
        assert_eq!(dispatch(&server, &post(update, body)).await.status, 400);
    }

    let valid_report = || {
        json!({
            "book_id": "1001",
            "item_id": "1002",
            "vid_index": 4,
            "current_play_time": 12000,
            "current_total_time": 60000,
            "episode_count": 30,
            "read_timestamp_ms": 1_765_000_000_000i64,
            "book_type": 2,
            "progress": 2000,
            "player_cumulative_total_duration": 12000
        })
    };
    let mut invalid = vec![
        json!({}),
        json!({"cookie": cookie, "report": {}}),
        json!({"cookie": "", "report": valid_report()}),
    ];
    for (field, value) in [
        ("book_id", json!("bad")),
        ("item_id", json!("")),
        ("vid_index", json!(0)),
        ("current_play_time", json!(-1)),
        ("read_timestamp_ms", json!(1)),
        ("progress", json!(10001)),
        ("book_type", json!(0)),
    ] {
        let mut report = valid_report();
        report[field] = value;
        invalid.push(json!({"cookie": cookie, "report": report}));
    }
    for body in invalid {
        assert_eq!(dispatch(&server, &post(progress, body)).await.status, 400);
    }
}
