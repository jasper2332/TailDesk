//! Per-stream measurements. No capture buffers or encoded packets are queued here.
use base::message_proto::{video_frame::Union, TaildeskTiming, VideoFrame};
use hbb_common::ResultType;
use scrap::{
    codec::{Encoder, EncoderCfg},
    vpxcodec::VpxVideoCodecId,
    EncodeInput,
};
use std::{
    collections::VecDeque,
    sync::atomic::{AtomicU64, Ordering},
    time::{Duration, Instant},
};

static NEXT_FRAME: AtomicU64 = AtomicU64::new(1);
const MAX_PENDING_TIMESTAMPS: usize = 16;

#[derive(Default)]
pub(super) struct InputTime {
    pub(super) capture: Duration,
    pub(super) convert: Duration,
}

struct Submission {
    ms: i64,
    input: InputTime,
    submitted: Instant,
    profile: &'static str,
}

pub(super) struct Measurements {
    name: String,
    pending: VecDeque<Submission>,
}

impl Measurements {
    pub(super) fn new(config: &EncoderCfg) -> Self {
        let name = match config {
            EncoderCfg::VPX(config) => match config.codec {
                VpxVideoCodecId::VP8 => "libvpx VP8".to_owned(),
                VpxVideoCodecId::VP9 => "libvpx VP9".to_owned(),
            },
            EncoderCfg::AOM(_) => "libaom AV1".to_owned(),
            #[cfg(feature = "hwcodec")]
            EncoderCfg::HWRAM(config) => config.name.clone(),
            #[cfg(feature = "vram")]
            EncoderCfg::VRAM(config) => {
                let api = match config.feature.vendor {
                    scrap::vram::Driver::NV => "NVENC",
                    scrap::vram::Driver::MFX => "QSV",
                    scrap::vram::Driver::AMF => "AMF",
                    _ => "FFmpeg",
                };
                format!("{:?} {api} (VRAM)", config.feature.data_format)
            }
        };
        Self {
            name,
            pending: VecDeque::new(),
        }
    }

    pub(super) fn encode(
        &mut self,
        encoder: &mut Encoder,
        frame: EncodeInput,
        ms: i64,
        input: InputTime,
    ) -> ResultType<VideoFrame> {
        let hardware = encoder.is_hardware();
        let profile = crate::taildesk::TaildeskEngine::active_profile();
        let submitted = Instant::now();
        let result = encoder.encode_to_message(frame, ms);
        let finished = Instant::now();
        let sample = Submission {
            ms,
            input,
            submitted,
            profile,
        };
        // VideoToolbox can drain earlier submissions. Even low-delay H.26x
        // encoders may return several packets in one call.
        if hardware || !encoder.latency_free() {
            if self.pending.len() == MAX_PENDING_TIMESTAMPS {
                self.pending.pop_front();
            }
            self.pending.push_back(sample);
            let mut vf = result?;
            let original = self.take_output(&vf);
            self.annotate(&mut vf, original, finished, hardware);
            Ok(vf)
        } else {
            let mut vf = result?;
            self.annotate(&mut vf, Some(sample), finished, hardware);
            Ok(vf)
        }
    }

    fn take_output(&mut self, vf: &VideoFrame) -> Option<Submission> {
        let frames = match vf.union.as_ref()? {
            Union::H264s(frames) | Union::H265s(frames) => &frames.frames,
            _ => return None,
        };
        let pts = frames.first()?.pts;
        // One callback represents the last decoded image, which need not be
        // the last packet. Only a unique PTS and submission are attributable.
        // Retire every match so a later drain cannot reuse a consumed timestamp.
        let mut sample = None;
        let mut ambiguous = false;
        for packet in frames {
            ambiguous |= packet.pts != pts;
            while let Some(index) = self.pending.iter().position(|item| item.ms == packet.pts) {
                ambiguous |= sample.is_some();
                sample = self.pending.remove(index);
            }
        }
        if ambiguous { None } else { sample }
    }

    fn annotate(
        &self,
        vf: &mut VideoFrame,
        original: Option<Submission>,
        finished: Instant,
        hw_encode: bool,
    ) {
        let mut info = TaildeskTiming {
            frame_id: NEXT_FRAME.fetch_add(1, Ordering::Relaxed),
            encoder: self.name.clone(),
            hw_encode,
            ..Default::default()
        };
        if let Some(sample) = original {
            info.capture_us = sample.input.capture.as_micros() as u64;
            info.convert_us = sample.input.convert.as_micros() as u64;
            info.encode_us = finished.duration_since(sample.submitted).as_micros() as u64;
            info.profile = sample.profile.to_owned();
        }
        vf.taildesk_timing = Some(info).into();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use base::message_proto::{EncodedVideoFrame, EncodedVideoFrames};

    #[test]
    fn taildesk_delayed_packet_uses_source_timing_and_unknown_pts_omit_durations() {
        let submitted = Instant::now();
        let mut measurements = Measurements {
            name: "hevc_videotoolbox".to_owned(),
            pending: VecDeque::from([Submission {
                ms: 17,
                input: InputTime {
                    capture: Duration::from_micros(1711),
                    convert: Duration::from_micros(821),
                },
                submitted,
                profile: "smart_office",
            }]),
        };
        let mut vf = VideoFrame::new();
        vf.set_h265s(EncodedVideoFrames {
            frames: vec![EncodedVideoFrame {
                pts: 17,
                ..Default::default()
            }],
            ..Default::default()
        });
        let done = submitted + Duration::from_millis(26);
        let sample = measurements.take_output(&vf);
        measurements.annotate(&mut vf, sample, done, true);
        let info = vf.taildesk_timing.as_ref().unwrap();
        assert_eq!(info.capture_us, 1711);
        assert_eq!(info.convert_us, 821);
        assert_eq!(info.encode_us, 26_000);
        assert_eq!(info.queue_us, 0);
        assert_eq!(info.profile, "smart_office");
        assert!(info.hw_encode);
        let first_id = info.frame_id;
        let missing = measurements.take_output(&vf);
        measurements.annotate(&mut vf, missing, done, true);
        let info = vf.taildesk_timing.as_ref().unwrap();
        assert_ne!(info.frame_id, first_id);
        assert_eq!((info.capture_us, info.convert_us, info.encode_us), (0, 0, 0));
        assert!(info.profile.is_empty());
    }

    #[test]
    fn taildesk_batch_retires_all_pts_without_guessing_the_rendered_image() {
        let mut measurements = Measurements {
            name: "hevc_videotoolbox".to_owned(),
            pending: [17, 33, 50, 67, 67]
                .iter()
                .map(|&ms| Submission {
                    ms,
                    input: InputTime::default(),
                    submitted: Instant::now(),
                    profile: "smart_office",
                })
                .collect(),
        };
        let batch = |pts: &[i64]| {
            let mut vf = VideoFrame::new();
            vf.set_h265s(EncodedVideoFrames {
                frames: pts.iter().map(|&pts| EncodedVideoFrame {
                    pts,
                    ..Default::default()
                }).collect(),
                ..Default::default()
            });
            vf
        };
        for pts in [&[17, 33][..], &[17], &[33], &[67], &[67]] {
            assert!(measurements.take_output(&batch(pts)).is_none());
        }
        // Fragments sharing a PTS still identify a single submission.
        assert_eq!(measurements.take_output(&batch(&[50, 50])).unwrap().ms, 50);
    }
}
