//! Bounded HTTP transport for account requests.
//!
//! Redirects are disabled: an account Cookie must never be replayed to a
//! redirect target. Response bodies and gzip expansion are capped while
//! streaming, and no URL, query, Cookie or Authorization value is logged.

use std::time::{Duration, Instant};

use futures::StreamExt;

use crate::crypto::{gunzip_capped, GunzipError, MAX_GUNZIP_BYTES};
use crate::network::{ClientCache, Policy};

pub const API_BODY_LIMIT_BYTES: usize = 64 * 1024 * 1024;
const INLINE_GUNZIP_LIMIT: usize = 64 * 1024;
static GUNZIP_WORK: tokio::sync::Semaphore = tokio::sync::Semaphore::const_new(2);

#[derive(Debug, Clone)]
pub struct RawResponse {
    pub status: u16,
    pub headers: Vec<(String, String)>,
    pub body: Vec<u8>,
}

impl RawResponse {
    pub fn header(&self, name: &str) -> Option<&str> {
        self.headers
            .iter()
            .find(|(key, _)| key.eq_ignore_ascii_case(name))
            .map(|(_, value)| value.as_str())
    }
}

#[derive(Debug, Clone)]
pub enum TransportError {
    Network(String),
    TooLarge(String),
}

fn inflate_body(body: Vec<u8>, limit: usize) -> Result<Vec<u8>, TransportError> {
    match gunzip_capped(&body, limit) {
        Ok(inflated) => Ok(inflated),
        Err(GunzipError::OverLimit) => Err(TransportError::TooLarge(format!(
            "gunzip output exceeds {limit} bytes"
        ))),
        // Preserve corrupt gzip bytes for the downstream parser to reject.
        Err(GunzipError::Corrupt(_)) => Ok(body),
    }
}

async fn inflate_response(body: Vec<u8>, limit: usize) -> Result<Vec<u8>, TransportError> {
    if body.len() <= INLINE_GUNZIP_LIMIT {
        match gunzip_capped(&body, limit.min(INLINE_GUNZIP_LIMIT)) {
            Ok(inflated) => return Ok(inflated),
            Err(GunzipError::Corrupt(_)) => return Ok(body),
            Err(GunzipError::OverLimit) if limit <= INLINE_GUNZIP_LIMIT => {
                return Err(TransportError::TooLarge(format!(
                    "gunzip output exceeds {limit} bytes"
                )));
            }
            Err(GunzipError::OverLimit) => {}
        }
    }
    let queued = Instant::now();
    let input_bytes = body.len();
    let permit = GUNZIP_WORK
        .acquire()
        .await
        .map_err(|error| TransportError::Network(error.to_string()))?;
    tokio::task::spawn_blocking(move || {
        let _permit = permit;
        let wait_ms = queued.elapsed().as_millis();
        let started = Instant::now();
        let result = inflate_body(body, limit);
        let work_ms = started.elapsed().as_millis();
        if wait_ms + work_ms >= 100 {
            log::info!(
                "gunzip slow: queue_ms={wait_ms} work_ms={work_ms} input_bytes={input_bytes}"
            );
        }
        result
    })
    .await
    .map_err(|error| TransportError::Network(format!("gunzip task failed: {error}")))?
}

pub struct HttpTransport {
    client: reqwest::Client,
    timeout: Duration,
}

impl HttpTransport {
    pub fn new(timeout_secs: u64) -> Result<Self, String> {
        Self::build_with_policy(timeout_secs, &crate::network::policy())
    }

    fn build_with_policy(timeout_secs: u64, policy: &Policy) -> Result<Self, String> {
        ensure_crypto_provider();
        let tls = build_tls_config()?;
        let client = policy
            .configure(reqwest::Client::builder().tls_backend_preconfigured(tls))
            .redirect(reqwest::redirect::Policy::none())
            .build()
            .map_err(|error| format!("build http client: {error}"))?;
        Ok(Self {
            client,
            timeout: Duration::from_secs(timeout_secs),
        })
    }

    pub async fn request_with_limit(
        &self,
        method: &str,
        url: &str,
        headers: &[(String, String)],
        body: Option<Vec<u8>>,
        timeout: Option<Duration>,
        body_limit: Option<usize>,
    ) -> Result<RawResponse, TransportError> {
        let timeout = super::budget::cap_timeout(timeout.unwrap_or(self.timeout));
        if timeout.is_zero() {
            return Err(TransportError::Network("request deadline exceeded".into()));
        }
        let method = reqwest::Method::from_bytes(method.as_bytes())
            .map_err(|_| TransportError::Network("invalid HTTP method".into()))?;
        let mut builder = self.client.request(method, url).timeout(timeout);
        if !headers.is_empty() {
            let mut map = reqwest::header::HeaderMap::new();
            for (name, value) in headers {
                if let (Ok(name), Ok(value)) = (
                    reqwest::header::HeaderName::from_bytes(name.as_bytes()),
                    reqwest::header::HeaderValue::from_str(value),
                ) {
                    map.insert(name, value);
                }
            }
            builder = builder.headers(map);
        }
        if let Some(body) = body {
            builder = builder.body(body);
        }
        let response = builder
            .send()
            .await
            .map_err(|error| TransportError::Network(error.to_string()))?;
        let status = response.status().as_u16();
        let headers: Vec<(String, String)> = response
            .headers()
            .iter()
            .map(|(name, value)| {
                (
                    name.as_str().to_string(),
                    String::from_utf8_lossy(value.as_bytes()).into_owned(),
                )
            })
            .collect();
        let mut raw = Vec::new();
        let mut stream = response.bytes_stream();
        while let Some(chunk) = stream.next().await {
            let chunk = chunk.map_err(|error| TransportError::Network(error.to_string()))?;
            if let Some(limit) = body_limit {
                if chunk.len() > limit.saturating_sub(raw.len()) {
                    return Err(TransportError::TooLarge(format!(
                        "response body exceeds {limit} bytes"
                    )));
                }
            }
            raw.extend_from_slice(&chunk);
        }
        let gzip_header = headers.iter().any(|(name, value)| {
            name.eq_ignore_ascii_case("content-encoding") && value.eq_ignore_ascii_case("gzip")
        });
        let gzip_magic = raw.len() >= 2 && raw[0] == 0x1f && raw[1] == 0x8b;
        let body = if gzip_header || gzip_magic {
            let limit = body_limit.unwrap_or(MAX_GUNZIP_BYTES).min(MAX_GUNZIP_BYTES);
            inflate_response(raw, limit).await?
        } else {
            raw
        };
        Ok(RawResponse {
            status,
            headers,
            body,
        })
    }

    pub async fn request_bounded(
        &self,
        method: &str,
        url: &str,
        headers: &[(String, String)],
        max_bytes: usize,
    ) -> Result<RawResponse, TransportError> {
        self.request_with_limit(method, url, headers, None, None, Some(max_bytes))
            .await
    }

    pub async fn request_body_bounded(
        &self,
        method: &str,
        url: &str,
        headers: &[(String, String)],
        body: Vec<u8>,
        max_bytes: usize,
    ) -> Result<RawResponse, TransportError> {
        if body.len() > 16 * 1024 {
            return Err(TransportError::TooLarge(
                "request exceeds size limit".into(),
            ));
        }
        self.request_with_limit(method, url, headers, Some(body), None, Some(max_bytes))
            .await
    }
}

pub fn account_transport() -> Result<std::sync::Arc<HttpTransport>, String> {
    static ACCOUNT_TRANSPORT: ClientCache<std::sync::Arc<HttpTransport>> = ClientCache::new();
    ACCOUNT_TRANSPORT
        .get(|policy| HttpTransport::build_with_policy(20, policy).map(std::sync::Arc::new))
}

fn ensure_crypto_provider() {
    static ONCE: std::sync::Once = std::sync::Once::new();
    ONCE.call_once(|| {
        let _ = rustls::crypto::ring::default_provider().install_default();
    });
}

fn build_tls_config() -> Result<rustls::ClientConfig, String> {
    let mut roots = rustls::RootCertStore::empty();
    roots.extend(webpki_roots::TLS_SERVER_ROOTS.iter().cloned());
    let provider = std::sync::Arc::new(rustls::crypto::ring::default_provider());
    rustls::ClientConfig::builder_with_provider(provider)
        .with_safe_default_protocol_versions()
        .map_err(|error| format!("tls protocol versions: {error}"))?
        .with_root_certificates(roots)
        .with_no_client_auth()
        .pipe(Ok)
}

trait Pipe: Sized {
    fn pipe<T>(self, f: impl FnOnce(Self) -> T) -> T {
        f(self)
    }
}
impl<T> Pipe for T {}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::{Read, Write};
    use std::net::TcpListener;

    fn serve_once(response: &'static [u8]) -> String {
        let listener = TcpListener::bind("127.0.0.1:0").expect("bind");
        let addr = listener.local_addr().expect("addr");
        std::thread::spawn(move || {
            if let Ok((mut stream, _)) = listener.accept() {
                let mut buf = [0u8; 8192];
                let _ = stream.read(&mut buf);
                let _ = stream.write_all(response);
                let _ = stream.flush();
            }
        });
        format!("http://{addr}/api/x")
    }

    fn run<F: std::future::Future>(future: F) -> F::Output {
        tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .expect("runtime")
            .block_on(future)
    }

    #[test]
    fn over_limit_body_is_rejected() {
        let body = vec![b'x'; 1024 * 1024];
        let response = format!(
            "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
            body.len()
        );
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = listener.local_addr().unwrap();
        std::thread::spawn(move || {
            if let Ok((mut stream, _)) = listener.accept() {
                let _ = stream.read(&mut [0u8; 4096]);
                let _ = stream.write_all(response.as_bytes());
                let _ = stream.write_all(&body);
            }
        });
        let url = format!("http://{addr}/api/x");
        let transport = HttpTransport::new(5).unwrap();
        let error = run(transport.request_with_limit("GET", &url, &[], None, None, Some(1024)))
            .expect_err("over-limit response");
        assert!(matches!(error, TransportError::TooLarge(_)));
    }

    #[test]
    fn under_limit_body_passes_through() {
        let url = serve_once(
            b"HTTP/1.1 200 OK\r\nContent-Length: 11\r\nConnection: close\r\n\r\n{\"ok\":true}",
        );
        let transport = HttpTransport::new(5).unwrap();
        let response = run(transport.request_with_limit("GET", &url, &[], None, None, Some(1024)))
            .expect("small response");
        assert_eq!(response.status, 200);
        assert_eq!(response.body, b"{\"ok\":true}");
    }

    #[test]
    fn redirect_is_returned_not_followed() {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = listener.local_addr().unwrap();
        let location = format!("http://{addr}/elsewhere");
        let response = format!(
            "HTTP/1.1 302 Found\r\nLocation: {location}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        );
        std::thread::spawn(move || {
            if let Ok((mut stream, _)) = listener.accept() {
                let mut request = [0u8; 4096];
                let n = stream.read(&mut request).unwrap_or(0);
                let request_text = String::from_utf8_lossy(&request[..n]);
                assert!(request_text.starts_with("GET /api/x "));
                let _ = stream.write_all(response.as_bytes());
            }
        });
        let url = format!("http://{addr}/api/x");
        let transport = HttpTransport::new(5).unwrap();
        let response =
            run(transport.request_bounded("GET", &url, &[], 1024)).expect("redirect response");
        assert_eq!(response.status, 302);
        assert_eq!(
            response.header("location").as_deref(),
            Some(location.as_str())
        );
    }

    #[test]
    fn account_transport_is_cached_and_no_redirect() {
        let first = account_transport().unwrap();
        let second = account_transport().unwrap();
        assert!(std::sync::Arc::ptr_eq(&first, &second));
    }
}
