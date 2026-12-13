use super::*;
use base::message_proto::{DisplayInfo, Resolution, SupportedResolutions, TaildeskTiming};
use serde_json::{json, Value};
use std::time::Duration;

fn sample(id: u64) -> Sample {
    Sample {
        display: Some(0),
        host: Some(TaildeskTiming {
            frame_id: id,
            capture_us: 1000,
            convert_us: 1000,
            encode_us: 1000,
            queue_us: 1000,
            ..Default::default()
        }),
        queued: Duration::from_millis(1),
        decode: Duration::from_millis(1),
        render: Duration::from_millis(1),
        ..Default::default()
    }
}

fn status(engine: &TaildeskEngine) -> Value {
    let network = json!({"path":"direct","path_rtt_ms":8});
    serde_json::from_str(&engine.quality(&network, Profile::Office)).unwrap()
}

#[test]
fn taildesk_receipt_latches_original_frame_once_even_during_decode() {
    let engine = TaildeskEngine::default();
    let worker = engine.clone();
    worker.record(sample(11));
    worker.record(Sample { display: Some(1), ..sample(12) });
    let ack = r#"{"frame_id":11,"present_ms":4.375}"#;
    engine.command("taildesk-present", ack);
    worker.record(sample(13));
    let event = status(&engine);
    assert_eq!(event["display"], 0);
    assert_eq!(event["frame_id"], 11);
    assert_eq!(event["present_ms"], 4.375);
    assert!(event["network_ms"].is_null() && event["end_to_end_ms"].is_null());
    engine.command("taildesk-present", ack);
    let next = status(&engine);
    assert_eq!(next["frame_id"], 13);
    assert!(next["present_ms"].is_null());
}

#[test]
fn taildesk_receipts_are_bounded_and_round_local() {
    let old = TaildeskEngine::default();
    let new = TaildeskEngine::default();
    old.record(sample(2));
    new.record(sample(3));
    for bad in [
        "", "{}", r#"{"frame_id":2,"present_ms":1}"#,
        r#"{"frame_id":0,"present_ms":1}"#, r#"{"frame_id":3,"present_ms":-1}"#,
        r#"{"frame_id":3,"present_ms":1e900}"#, r#"{"frame_id":3,"present_ms":3001}"#,
        r#"{"frame_id":3,"present_ms":"2"}"#,
    ] {
        new.command("taildesk-present", bad);
        assert!(status(&new)["present_ms"].is_null());
    }
    for id in 4..=260 {
        new.record(sample(id));
    }
    new.command("taildesk-present", r#"{"frame_id":3,"present_ms":1}"#);
    assert!(status(&new)["present_ms"].is_null());
    for id in [260, 259] {
        new.command("taildesk-present", &json!({"frame_id":id,"present_ms":1}).to_string());
    }
    assert_eq!(status(&new)["frame_id"], 260);
    assert!(status(&old)["present_ms"].is_null());
}

#[test]
fn taildesk_total_requires_every_stage_and_a_calibrated_transit() {
    let engine = TaildeskEngine::default();
    for id in 1..=3 {
        let mut frame = sample(id);
        frame.calibrated_network = Some(Duration::from_millis(1));
        if id == 2 {
            frame.host.as_mut().unwrap().convert_us = 0;
        }
        engine.record(frame);
        if id != 1 {
            engine.command("taildesk-present", &json!({"frame_id":id,"present_ms":2.5}).to_string());
        }
        let total = status(&engine)["end_to_end_ms"].clone();
        if id == 3 {
            assert_eq!(total, 10.5);
        } else {
            assert!(total.is_null());
        }
    }
}

fn modes(sizes: &[(i32, i32)]) -> SupportedResolutions {
    SupportedResolutions {
        resolutions: sizes.iter().map(|&(width, height)| Resolution {
            width, height, ..Default::default()
        }).collect(),
        ..Default::default()
    }
}

fn peer(scale: f64) -> PeerInfo {
    let screen = DisplayInfo {
        width: 1280, height: 720, name: "A".into(), scale, online: true,
        ..Default::default()
    };
    PeerInfo {
        displays: vec![screen.clone(), DisplayInfo { name: "B".into(), ..screen }],
        resolutions: Some(modes(&[(1280, 720), (1920, 1080), (3840, 2160)])).into(),
        ..Default::default()
    }
}

const FIT: &str = "taildesk-fit-display";
const VIEW: &str = r#"{"display":0,"width":1920,"height":1080,"dpr":2.0}"#;

#[test]
fn taildesk_fit_uses_local_dpr_and_remote_scale_and_suppresses_repeats() {
    for (scale, width, height) in [(1.0, 3840, 2160), (2.0, 1920, 1080)] {
        let engine = TaildeskEngine::default();
        assert_eq!(engine.command(FIT, VIEW), None);
        engine.peer_info(&peer(scale));
        assert_eq!(engine.command(FIT, VIEW), Some(Action::ChangeResolution(0, width, height)));
        assert_eq!(engine.command(FIT, VIEW), None);
        let mut update = peer(scale);
        update.resolutions = None.into();
        engine.peer_info(&update);
        let display = SwitchDisplay {
            width: 3840, height: 2160, resolutions: peer(scale).resolutions, ..Default::default()
        };
        assert!(engine.switch_display(&display));
        assert!(!engine.switch_display(&display));
        assert_eq!(engine.command(FIT, VIEW), None);
    }
}

#[test]
fn taildesk_switch_and_hotplug_never_borrow_other_monitors_modes() {
    let engine = TaildeskEngine::default();
    let mut info = peer(1.0);
    engine.peer_info(&info);
    let second = r#"{"display":1,"width":1600.25,"height":900,"dpr":1.2}"#;
    assert_eq!(engine.command(FIT, second), None);
    let change = SwitchDisplay {
        display: 1, width: 1280, height: 720,
        resolutions: Some(modes(&[(0, 0), (1920, 1200), (1808, 1017)])).into(),
        ..Default::default()
    };
    assert!(!engine.switch_display(&change));
    assert_eq!(engine.command(FIT, second), Some(Action::ChangeResolution(1, 1808, 1017)));
    info.displays[1].name = "replacement".into();
    engine.peer_info(&info);
    assert_eq!(engine.command(FIT, second), None);
    info.displays.clear();
    engine.peer_info(&info);
    assert_eq!(engine.command(FIT, VIEW), None);
}

#[test]
fn taildesk_fit_rejects_unsupported_and_invalid_inputs() {
    let engine = TaildeskEngine::default();
    let mut info = peer(1.0);
    engine.peer_info(&info);
    for input in [
        "{}", r#"{"display":0,"width":123,"height":12}"#,
        r#"{"display":-1,"width":1920,"height":1080,"dpr":2}"#,
        r#"{"display":0,"width":0,"height":1080,"dpr":2}"#,
        r#"{"display":0,"width":1920,"height":1080,"dpr":-2}"#,
        r#"{"display":0,"width":1e300,"height":1080,"dpr":1e300}"#,
    ] {
        assert_eq!(engine.command(FIT, input), None);
    }
    info.displays[0].online = false;
    engine.peer_info(&info);
    assert_eq!(engine.command(FIT, VIEW), None);
    info.displays[0].online = true;
    info.resolutions = Some(modes(&[])).into();
    engine.peer_info(&info);
    assert_eq!(engine.command(FIT, VIEW), None);
}

#[test]
fn taildesk_existing_commands_and_quality_use_the_same_engine() {
    let e = TaildeskEngine::default();
    assert_eq!(e.command("taildesk-release-modifiers", "1"), Some(Action::ReleaseModifiers));
    assert_eq!(e.command("taildesk-warmup", "1"), Some(Action::Warmup));
    assert_eq!(e.command("taildesk-warmup", "0"), None);
    assert_eq!(e.command("other", "1"), None);
    let mut options = base::message_proto::OptionMessage::new();
    apply_profile(Profile::Smooth, &mut options);
    assert_eq!(options.taildesk_profile, "smooth");
    assert_eq!(KEY, "taildesk-quality");
    TaildeskEngine::set_viewer_profile(-42, "smart_office");
    assert_eq!(TaildeskEngine::active_profile(), "smart_office");
    TaildeskEngine::remove_viewer(-42);
}
