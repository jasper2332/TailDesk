// Compile the same engine and protobuf types as the app without a native renderer.
#[path = "../../../src/taildesk/engine.rs"]
mod engine;
#[allow(dead_code)]
#[path = "../../../src/taildesk/wire.rs"]
mod wire;

#[test]
fn taildesk_protocol_round_trip() {
    use base::message_proto::{Message, Misc, OptionMessage, TaildeskTiming, VideoFrame};
    use hbb_common::protobuf::Message as _;

    let mut message = Message::new();
    let mut misc = Misc::new();
    misc.set_taildesk_release_modifiers(true);
    message.set_misc(misc);
    let wire = message.write_to_bytes().unwrap();
    assert!(Message::parse_from_bytes(&wire).unwrap().misc().taildesk_release_modifiers());

    let mut misc = Misc::new();
    misc.set_option(OptionMessage {
        taildesk_profile: "text_ultra".into(),
        ..Default::default()
    });
    message.set_misc(misc);
    let wire = message.write_to_bytes().unwrap();
    let decoded = Message::parse_from_bytes(&wire).unwrap();
    assert_eq!(decoded.misc().option().taildesk_profile, "text_ultra");

    let mut frame = VideoFrame::new();
    frame.taildesk_timing = Some(TaildeskTiming {
        frame_id: 99,
        queue_us: 575,
        encoder: "libvpx VP9".to_owned(),
        ..Default::default()
    }).into();
    message.set_video_frame(frame);
    let wire = message.write_to_bytes().unwrap();
    let decoded = Message::parse_from_bytes(&wire).unwrap();
    let sample = decoded.video_frame().taildesk_timing.as_ref().unwrap();
    assert_eq!((sample.frame_id, sample.queue_us), (99, 575));
    assert_eq!(sample.encoder, "libvpx VP9");
}
