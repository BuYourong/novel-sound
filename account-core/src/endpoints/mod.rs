//! Account request context and fixed local handler registry.

pub mod account_history;
pub mod account_library;
pub mod account_sync;
pub mod base;
pub mod comments;
pub mod hongguo_account;
pub mod util;

use std::sync::Arc;

use serde_json::Value;

use crate::config::Config;
use crate::device::DevicePool;
use crate::error::ApiResult;
use crate::filter::FilterManager;
use crate::upstream::UpstreamClient;

/// Query/parameter bag used by the account paragraph-comment adapter.
#[derive(Debug, Clone, Default)]
pub struct Params {
    items: Vec<(String, String)>,
}

impl Params {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn get_str(&self, key: &str) -> String {
        self.get(key).unwrap_or("").to_string()
    }

    pub fn get(&self, key: &str) -> Option<&str> {
        self.items
            .iter()
            .find(|(k, _)| k == key)
            .map(|(_, value)| value.as_str())
    }

    pub fn set(&mut self, key: &str, value: impl Into<String>) {
        let value = value.into();
        self.items.retain(|(k, _)| k != key);
        self.items.push((key.to_string(), value));
    }
}

/// Shared state for all account handlers.
pub struct Ctx {
    pub up: Arc<UpstreamClient>,
    pub pool: Arc<DevicePool>,
    pub cfg: Arc<Config>,
    pub filters: Arc<FilterManager>,
}

pub struct Server {
    pub ctx: Arc<Ctx>,
    pub(crate) lifetime: tokio_util::sync::CancellationToken,
}

impl Server {
    pub fn for_account(ctx: Arc<Ctx>) -> Self {
        Self {
            ctx,
            lifetime: tokio_util::sync::CancellationToken::new(),
        }
    }

    pub fn cancel_requests(&self) {
        self.lifetime.cancel();
    }
}

/// Compatibility alias used by the frozen paragraph-comment helper.
pub type Handler =
    for<'a> fn(&'a Ctx, &'a Params) -> futures::future::BoxFuture<'a, ApiResult<Value>>;
