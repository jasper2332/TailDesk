use super::Profile;
use base::message_proto::TaildeskTiming;
use serde_derive::Deserialize;
use serde_json::json;
use std::{
    collections::VecDeque,
    time::{Duration, Instant},
};

#[derive(Deserialize)]
pub(super) struct Presentation {
    frame_id: u64,
    present_ms: f64,
}

// Store only timings, never pixels. A receipt can arrive after subsequent decodes.
// An acknowledged sample is emitted exactly once, with its own original timings.
const MAX_HISTORY: usize = 240;
const RECEIPT_WINDOW: Duration = Duration::from_secs(3);

#[derive(Default)]
pub(super) struct Telemetry {
    history: VecDeque<(Instant, Sample)>,
    pending: Option<(Sample, f64)>,
    last_receipt: Option<u64>,
}

impl Telemetry {
    pub(super) fn record(&mut self, sample: Sample) {
        if self.history.len() == MAX_HISTORY {
            self.history.pop_front();
        }
        self.history.push_back((Instant::now(), sample));
    }

    pub(super) fn present(&mut self, receipt: Presentation) {
        let Presentation { frame_id, present_ms } = receipt;
        if !(0.0..=RECEIPT_WINDOW.as_millis() as f64).contains(&present_ms)
            || self.last_receipt.is_some_and(|last| frame_id <= last)
        {
            return;
        }
        if let Some((_, sample)) = self.history.iter().rev().find(|(at, sample)| {
            sample.id() == Some(frame_id) && at.elapsed() <= RECEIPT_WINDOW
        }) {
            self.last_receipt = Some(frame_id);
            self.pending = Some((sample.clone(), present_ms));
        }
    }

    pub(super) fn take(&mut self) -> (Sample, Option<f64>) {
        match self.pending.take() {
            Some((sample, ms)) => (sample, Some(ms)),
            None => (self.history.back().map(|(_, s)| s.clone()).unwrap_or_default(), None),
        }
    }
}

#[derive(Clone, Default)]
pub(crate) struct Sample {
    pub display: Option<usize>,
    pub host: Option<TaildeskTiming>,
    pub queued: Duration,
    pub decode: Duration,
    pub render: Duration,
    pub decoder: &'static str,
    pub accelerated: bool,
    // Only a calibrated per-frame transit measurement can populate this.
    pub calibrated_network: Option<Duration>,
}

impl Sample {
    fn id(&self) -> Option<u64> {
        self.display?;
        self.host.as_ref().map(|h| h.frame_id).filter(|&id| id != 0)
    }

    pub(super) fn json(
        &self,
        network: &serde_json::Value,
        profile: Profile,
        present_ms: Option<f64>,
    ) -> String {
        let host = self.host.as_ref();
        let ms = |us: u64| (us > 0).then_some(us as f64 / 1000.0);
        let local = |d: Duration| self.display.map(|_| d.as_secs_f64() * 1000.0);
        let encoder = host.map(|t| t.encoder.as_str()).filter(|s| !s.is_empty());
        let network_ms = self.calibrated_network.and_then(local);
        let total = || {
            let timing = host.filter(|h| h.frame_id != 0)?;
            if self.queued.is_zero() || self.decode.is_zero() || self.render.is_zero() {
                return None;
            }
            Some(ms(timing.capture_us)? + ms(timing.convert_us)? + ms(timing.encode_us)?
                + ms(timing.queue_us)? + network_ms? + local(self.queued)? + local(self.decode)?
                + local(self.render)? + present_ms?)
        };
        json!({
            "transport": "tcp", "profile": profile.name(),
            "encoder_profile": host.and_then(|t| Profile::parse(&t.profile)).map(Profile::name),
            "display": self.display, "frame_id": self.id(),
            "path": network["path"], "region": network["region"],
            "path_rtt_ms": network["path_rtt_ms"], "warming": network["warming"],
            "encoder": encoder, "hw_encode": host.filter(|_| encoder.is_some()).map(|t| t.hw_encode),
            "decoder": self.display.map(|_| self.decoder),
            "hw_decode": self.display.map(|_| self.accelerated),
            "capture_ms": host.and_then(|t| ms(t.capture_us)),
            "convert_ms": host.and_then(|t| ms(t.convert_us)),
            "encode_ms": host.and_then(|t| ms(t.encode_us)),
            "queue_ms": host.and_then(|t| ms(t.queue_us)),
            "network_ms": network_ms, "decode_queue_ms": local(self.queued),
            "decode_ms": local(self.decode), "render_ms": local(self.render),
            "present_ms": present_ms, "end_to_end_ms": total()
        }).to_string()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn unknown() -> serde_json::Value {
        json!({"path": "unknown", "region": null, "path_rtt_ms": null, "warming": false})
    }

    #[test]
    fn taildesk_expired_frame_and_unmeasured_local_stages_never_produce_a_total() {
        let mut tracker = Telemetry::default();
        let sample = Sample {
            display: Some(0),
            host: Some(TaildeskTiming {
                frame_id: 33, capture_us: 1, convert_us: 1, encode_us: 1, queue_us: 1,
                ..Default::default()
            }),
            calibrated_network: Some(Duration::from_millis(1)),
            ..Default::default()
        };
        let event: serde_json::Value = serde_json::from_str(
            &sample.json(&unknown(), Profile::Office, Some(1.0))
        ).unwrap();
        assert!(event["end_to_end_ms"].is_null());
        tracker.history.push_back((Instant::now() - RECEIPT_WINDOW - Duration::from_millis(1), sample));
        tracker.present(Presentation { frame_id: 33, present_ms: 2.0 });
        assert!(tracker.take().1.is_none());
    }

    #[test]
    fn taildesk_empty_sample_matches_the_shared_ffi_contract() {
        let contract = include_str!("../../docs/3.0-ffi-contract.md");
        let example = contract.split_once("```json").unwrap().1.split_once("```").unwrap().0;
        let expected: serde_json::Value = serde_json::from_str(example).unwrap();
        let event = Sample::default().json(&unknown(), Profile::Office, None);
        let actual: serde_json::Value = serde_json::from_str(&event).unwrap();
        assert_eq!(actual, expected);
    }

    #[test]
    fn taildesk_timing_does_not_invent_missing_measurements() {
        let sample = Sample {
            display: Some(0),
            host: Some(TaildeskTiming {
                profile: "text_ultra".into(),
                encode_us: 1125,
                ..Default::default()
            }),
            ..Default::default()
        };
        let data: serde_json::Value = serde_json::from_str(&sample.json(&unknown(), Profile::Office, None)).unwrap();
        assert_eq!(data["profile"], "smart_office");
        assert_eq!(data["encoder_profile"], "text_ultra");
        assert_eq!(data["encode_ms"], 1.125);
        for name in ["capture_ms", "hw_encode", "present_ms", "network_ms", "end_to_end_ms"] {
            assert!(data[name].is_null());
        }
    }
}
