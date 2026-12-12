//! Signed upstream requests with bounded device-pool rotation.
//!
//! This account-only snapshot intentionally omits playback doors, anonymous
//! playback identities, video streaming and playback tracing.

use std::sync::Arc;
use std::time::Duration;

use crate::device::{Device, DevicePool};
use crate::sign::Manager;
use crate::upstream::http::{HttpTransport, TransportError};

pub const DEFAULT_USER_AGENT: &str = "com.dragon.read/66732 (Linux; U; Android 10; zh_CN; Pixel 4 XL; Build/QD1A.190821.007;tt-ok/3.12.13.4-tiktok)";

fn is_auth_fail_status(status: u16) -> bool {
    matches!(status, 401 | 403)
}

fn is_retryable_status(status: u16) -> bool {
    status == 429 || (500..=599).contains(&status)
}

const TRANSIENT_RETRIES: usize = 2;
const TRANSIENT_BACKOFF: Duration = Duration::from_millis(200);
const RETRY_AFTER_CAP: Duration = Duration::from_secs(5);

fn parse_retry_after(value: Option<&str>) -> Option<Duration> {
    let secs = value?.trim().parse::<u64>().ok()?;
    Some(Duration::from_secs(secs).min(RETRY_AFTER_CAP))
}

#[derive(Debug, Clone)]
pub enum ClientError {
    DeviceFailed(String),
    Transient {
        message: String,
        retry_after: Option<Duration>,
    },
    Http(String),
    Other(String),
}

impl ClientError {
    pub fn is_device_failed(&self) -> bool {
        matches!(self, ClientError::DeviceFailed(_))
    }
}

impl std::fmt::Display for ClientError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            ClientError::DeviceFailed(m) => write!(f, "device failed: {m}"),
            ClientError::Transient { message, .. } => f.write_str(message),
            ClientError::Http(m) => f.write_str(m),
            ClientError::Other(m) => f.write_str(m),
        }
    }
}

impl std::error::Error for ClientError {}

#[derive(Debug, Clone)]
pub struct PinnedDevice {
    pub device_id: String,
}

#[derive(Debug, Clone, Default)]
pub struct UpstreamRequest {
    pub method: Option<String>,
    pub url: String,
    pub body: Option<Vec<u8>>,
    pub headers: Vec<(String, String)>,
    pub no_sign: bool,
    pub pin: Option<PinnedDevice>,
}

pub struct UpstreamClient {
    http: HttpTransport,
    sign: Manager,
    pool: Arc<DevicePool>,
    max_retries: usize,
    mock_origin: Option<String>,
}

impl UpstreamClient {
    pub fn new(pool: Arc<DevicePool>, sign: Manager) -> Result<Self, String> {
        Self::build(pool, sign, None)
    }

    pub fn with_mock_origin(
        pool: Arc<DevicePool>,
        sign: Manager,
        origin: impl Into<String>,
    ) -> Result<Self, String> {
        Self::build(pool, sign, Some(origin.into()))
    }

    fn build(
        pool: Arc<DevicePool>,
        sign: Manager,
        mock_origin: Option<String>,
    ) -> Result<Self, String> {
        Ok(UpstreamClient {
            http: HttpTransport::new(15)?,
            sign,
            pool,
            max_retries: 3,
            mock_origin,
        })
    }

    pub(crate) fn effective_url(&self, url: &str) -> String {
        let Some(origin) = self.mock_origin.as_deref() else {
            return url.to_string();
        };
        match url::Url::parse(url) {
            Ok(parsed) => {
                let origin = origin.trim_end_matches('/');
                let mut out = format!("{origin}{}", parsed.path());
                if let Some(query) = parsed.query() {
                    out.push('?');
                    out.push_str(query);
                }
                out
            }
            Err(_) => url.to_string(),
        }
    }

    pub async fn do_request_capped(
        &self,
        req: &UpstreamRequest,
        body_limit: usize,
    ) -> Result<(Vec<u8>, Vec<(String, String)>), ClientError> {
        self.do_resp(req, Some(body_limit), !req.no_sign).await
    }

    async fn do_resp(
        &self,
        req: &UpstreamRequest,
        body_limit: Option<usize>,
        auth_is_device_failure: bool,
    ) -> Result<(Vec<u8>, Vec<(String, String)>), ClientError> {
        let target = self.effective_url(&req.url);
        let parsed = url::Url::parse(&target)
            .map_err(|error| ClientError::Other(format!("parse url: {error}")))?;
        let method = req
            .method
            .clone()
            .filter(|m| !m.is_empty())
            .unwrap_or_else(|| {
                if req.body.is_some() {
                    "POST".to_string()
                } else {
                    "GET".to_string()
                }
            });
        let mut headers = vec![("User-Agent".to_string(), DEFAULT_USER_AGENT.to_string())];
        for (name, value) in &req.headers {
            headers.retain(|(existing, _)| !existing.eq_ignore_ascii_case(name));
            headers.push((name.clone(), value.clone()));
        }
        if !req.no_sign {
            let signature = self
                .sign
                .generate_headers(parsed.query().unwrap_or(""), req.body.as_deref());
            for (name, value) in signature {
                headers.retain(|(existing, _)| !existing.eq_ignore_ascii_case(&name));
                headers.push((name, value));
            }
        }

        let response = self
            .http
            .request_with_limit(
                &method,
                &target,
                &headers,
                req.body.clone(),
                None,
                body_limit,
            )
            .await
            .map_err(|error| match error {
                TransportError::Network(message) => ClientError::Transient {
                    message,
                    retry_after: None,
                },
                TransportError::TooLarge(message) => ClientError::Other(message),
            })?;

        if response.status != 200 {
            if is_auth_fail_status(response.status) && auth_is_device_failure {
                return Err(ClientError::DeviceFailed(format!(
                    "HTTP {}",
                    response.status
                )));
            }
            if is_retryable_status(response.status) {
                return Err(ClientError::Transient {
                    message: format!("HTTP {}", response.status),
                    retry_after: parse_retry_after(response.header("retry-after")),
                });
            }
            return Err(ClientError::Http(format!("HTTP {}", response.status)));
        }
        Ok((response.body, response.headers))
    }

    async fn do_with_transient_retry(
        &self,
        request: &UpstreamRequest,
        body_limit: Option<usize>,
        auth_is_device_failure: bool,
    ) -> Result<(Vec<u8>, Vec<(String, String)>), ClientError> {
        let mut attempt = 0;
        let mut delay = TRANSIENT_BACKOFF;
        loop {
            match self
                .do_resp(request, body_limit, auth_is_device_failure)
                .await
            {
                Err(error @ ClientError::Transient { retry_after, .. })
                    if attempt < TRANSIENT_RETRIES =>
                {
                    if !super::budget::retry_pause(retry_after.unwrap_or(delay)).await {
                        return Err(error);
                    }
                    delay = (delay * 2).min(RETRY_AFTER_CAP);
                    attempt += 1;
                }
                result => return result,
            }
        }
    }

    pub async fn do_with_device_capped(
        &self,
        req: &UpstreamRequest,
        body_limit: usize,
    ) -> Result<(Vec<u8>, Device), ClientError> {
        let mut last_error = None;
        let mut pin = req.pin.clone();

        for _ in 0..self.max_retries {
            let device = match &pin {
                Some(pinned) => match self.pool.get_by_id(&pinned.device_id).await {
                    Ok(device) => device,
                    Err(_) => self
                        .pool
                        .get()
                        .await
                        .map_err(|error| ClientError::Other(format!("get device: {error}")))?,
                },
                None => self
                    .pool
                    .get()
                    .await
                    .map_err(|error| ClientError::Other(format!("get device: {error}")))?,
            };
            let mut attempt = req.clone();
            attempt.url = substitute_device(&req.url, &device);
            attempt.pin = None;

            match self
                .do_with_transient_retry(&attempt, Some(body_limit), !attempt.no_sign)
                .await
            {
                Ok((data, _)) => return Ok((data, device)),
                Err(error) => {
                    last_error = Some(error.clone());
                    if error.is_device_failed() {
                        if super::budget::remaining().is_some_and(|left| left.is_zero()) {
                            return Err(error);
                        }
                        let _ = self.pool.replace_failed(&device.device_id).await;
                        pin = None;
                        if !super::budget::retry_pause(Duration::from_millis(100)).await {
                            return Err(error);
                        }
                        continue;
                    }
                    return Err(error);
                }
            }
        }
        Err(ClientError::Other(format!(
            "device request failed after {} retries: {}",
            self.max_retries,
            last_error.map(|e| e.to_string()).unwrap_or_default()
        )))
    }
}

pub fn substitute_device(raw_url: &str, dev: &Device) -> String {
    let openudid = if dev.openudid.is_empty() {
        dev.device_id.as_str()
    } else {
        dev.openudid.as_str()
    };
    [
        ("{device_id}", dev.device_id.as_str()),
        ("{install_id}", dev.install_id.as_str()),
        ("{secret_key}", dev.secret_key.as_str()),
        ("{cdid}", dev.cdid.as_str()),
        ("{openudid}", openudid),
    ]
    .into_iter()
    .fold(raw_url.to_owned(), |url, (token, value)| {
        url.replace(token, value)
    })
}

#[cfg(test)]
mod tests {
    use super::{parse_retry_after, substitute_device, RETRY_AFTER_CAP};
    use crate::device::Device;
    use std::time::Duration;

    fn pooled_device(openudid: &str) -> Device {
        Device {
            device_id: "pool-device".into(),
            install_id: "pool-install".into(),
            secret_key: "pool-secret".into(),
            platform: "android".to_string(),
            status: "active".to_string(),
            created_time: "2026-01-01 00:00:00".to_string(),
            last_used: "2026-01-01 00:00:00".to_string(),
            use_count: 0,
            cdid: "pool-cdid".into(),
            openudid: openudid.into(),
            registered_version_code: String::new(),
        }
    }

    #[test]
    fn expands_the_selected_identity_in_token_order() {
        let template = "https://example.invalid/?device_id={device_id}&iid={install_id}\
&key={secret_key}&cdid={cdid}&openudid={openudid}&again={openudid}&unknown={other}";
        let mut selected = pooled_device("pool-open");
        assert_eq!(
            substitute_device(template, &selected),
            "https://example.invalid/?device_id=pool-device&iid=pool-install\
&key=pool-secret&cdid=pool-cdid&openudid=pool-open&again=pool-open&unknown={other}"
        );
        selected.device_id = "{install_id}".into();
        selected.install_id = "{secret_key}".into();
        selected.secret_key = "{cdid}".into();
        selected.cdid = "{openudid}".into();
        assert_eq!(
            substitute_device(template, &selected),
            "https://example.invalid/?device_id=pool-open&iid=pool-open\
&key=pool-open&cdid=pool-open&openudid=pool-open&again=pool-open&unknown={other}"
        );
        selected.openudid = "{device_id}".into();
        assert_eq!(
            substitute_device("{device_id}|{openudid}", &selected),
            "{device_id}|{device_id}"
        );
    }

    #[test]
    fn a_pool_entry_without_openudid_falls_back_to_its_own_device_id() {
        let mut legacy = pooled_device("");
        legacy.cdid.clear();
        assert_eq!(
            substitute_device("openudid={openudid}&cdid={cdid}", &legacy),
            "openudid=pool-device&cdid="
        );
        legacy.device_id = "{install_id}".into();
        assert_eq!(
            substitute_device("device_id={device_id}&openudid={openudid}", &legacy),
            "device_id=pool-install&openudid={install_id}"
        );
    }

    #[test]
    fn retry_after_seconds_are_parsed_and_capped() {
        assert_eq!(parse_retry_after(Some("2")), Some(Duration::from_secs(2)));
        assert_eq!(parse_retry_after(Some(" 0 ")), Some(Duration::ZERO));
        assert_eq!(parse_retry_after(Some("3600")), Some(RETRY_AFTER_CAP));
        for raw in ["Wed, 21 Oct 2015 07:28:00 GMT", "-1", "1.5", "sometime"] {
            assert_eq!(parse_retry_after(Some(raw)), None, "{raw}");
        }
    }
}
