//! Session API and product boundary. Only this module can reach the Tailnet provider.
#[cfg(any(feature = "tailnet", test))]
#[path = "tailnet.rs"]
mod tailnet;
#[cfg(feature = "tailnet")]
#[path = "taildesk/engine.rs"]
mod engine;
#[cfg(feature = "tailnet")]
#[path = "taildesk/adapter.rs"]
mod adapter;
#[cfg(feature = "tailnet")]
#[path = "taildesk/wire.rs"]
mod wire;
#[cfg(feature = "tailnet")]
pub(crate) use wire::{CursorSlot, Event as WireEvent};
#[cfg(feature = "tailnet")]
pub(crate) use engine::{Sample, TaildeskEngine};

#[cfg(not(feature = "tailnet"))]
pub(crate) struct TaildeskEngine;

#[path = "taildesk/policy.rs"]
mod policy;

#[cfg(all(test, feature = "tailnet", feature = "flutter"))]
#[path = "taildesk/session_tests.rs"]
mod session_tests;
