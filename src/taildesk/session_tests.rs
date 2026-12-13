//! Exercise the actual application session and the existing outgoing message queue.
use super::{Sample, TaildeskEngine};
use crate::{client::Data, flutter::FlutterHandler, ui_session_interface::Session};
use base::message_proto::{DisplayInfo, PeerInfo, Resolution, SupportedResolutions, TaildeskTiming};
use hbb_common::{rendezvous_proto::ConnType, tokio::sync::mpsc};
use serde_json::Value;

#[test]
fn taildesk_session_fit_sends_one_indexed_message_only_for_remote_control() {
    let session = Session::<FlutterHandler>::default();
    let (tx, mut rx) = mpsc::unbounded_channel();
    *session.sender.write().unwrap() = Some(tx);
    let engine = TaildeskEngine::begin_round(&session);
    let display = DisplayInfo { width: 1280, height: 720, online: true, ..Default::default() };
    engine.peer_info(&PeerInfo {
        current_display: 1,
        displays: vec![display.clone(), display],
        resolutions: Some(SupportedResolutions {
            resolutions: vec![Resolution { width: 1920, height: 1080, ..Default::default() }],
            ..Default::default()
        }).into(),
        ..Default::default()
    });
    let fit = || TaildeskEngine::set_common(
        &session, "taildesk-fit-display",
        r#"{"display":1,"width":960,"height":540,"dpr":2.0}"#,
    );
    session.lc.write().unwrap().conn_type = ConnType::DEFAULT_CONN;
    fit();
    assert!(rx.try_recv().is_err()); // Unversioned legacy host.
    session.lc.write().unwrap().version = hbb_common::get_version_number("1.5.1");
    session.lc.write().unwrap().conn_type = ConnType::FILE_TRANSFER;
    fit();
    assert!(rx.try_recv().is_err());
    session.lc.write().unwrap().conn_type = ConnType::DEFAULT_CONN;
    fit();
    fit();
    let Data::Message(msg) = rx.try_recv().unwrap() else { panic!("expected display change") };
    let change = msg.misc().change_display_resolution();
    assert_eq!(change.display, 1);
    assert_eq!((change.resolution.width, change.resolution.height), (1920, 1080));
    assert!(rx.try_recv().is_err());
}

#[test]
fn taildesk_session_reconnect_detaches_old_video_worker() {
    let session = Session::<FlutterHandler>::default();
    session.lc.write().unwrap().conn_type = ConnType::DEFAULT_CONN;
    let old = TaildeskEngine::begin_round(&session);
    let current = TaildeskEngine::begin_round(&session);
    let submit = |engine: &TaildeskEngine| engine.record(Sample {
        display: Some(0),
        host: Some(TaildeskTiming { frame_id: 44, ..Default::default() }),
        ..Default::default()
    });
    let ack = || TaildeskEngine::set_common(
        &session, "taildesk-present", r#"{"frame_id":44,"present_ms":2.25}"#,
    );
    let status = || {
        let raw = current.status(&session.lc.read().unwrap());
        serde_json::from_str::<Value>(&raw).unwrap()
    };
    submit(&old);
    ack();
    assert!(status()["present_ms"].is_null());
    submit(&current);
    ack();
    let event = status();
    assert_eq!(event["present_ms"], 2.25);
    assert!(event["end_to_end_ms"].is_null());
}
