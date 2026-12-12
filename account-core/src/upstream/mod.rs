//! Signed upstream HTTP access with device-pool selection.

pub(crate) mod budget;
pub mod client;
pub mod http;

pub use client::{ClientError, PinnedDevice, UpstreamClient, UpstreamRequest};
pub use http::{HttpTransport, RawResponse, TransportError};
